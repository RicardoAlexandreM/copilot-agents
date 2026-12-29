#Requires -Version 5.1
<#
.SYNOPSIS
    Testes automatizados do copilot-agents.ps1.

.DESCRIPTION
    Executa cenários em diretórios temporários, com um remoto Git local simulado.
    Não usa a rede nem altera o repositório real. Uso:

      powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
#>
[CmdletBinding()]
param([switch]$KeepTemp)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('copilot-agents-testes-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($TempRoot)
$Script:Failures = New-Object System.Collections.Generic.List[string]
$Script:Passed = 0
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$AgentNames = @('analista', 'dev-backend', 'dev-frontend', 'documentador', 'po', 'qa', 'tl')
$PromptNames = @('analisar-projeto', 'documentar-projeto', 'estudar-tema', 'iniciar-projeto')
$MemoryNames = @('README', 'arquitetura', 'backend', 'backlog', 'diagnostico', 'documentacao', 'estudos', 'frontend', 'negocio', 'qualidade')
$LockRel = '.github\copilot-agents\copilot-agents.lock.json'
$DocNames = @('README', 'negocio\README', 'negocio\funcionalidades', 'negocio\regras-de-negocio', 'tecnico\README', 'tecnico\arquitetura', 'tecnico\componentes', 'tecnico\operacao')

# ---------------------------------------------------------------- utilitários

function Assert-True([bool]$Condition, [string]$Name, [string]$Detail = '') {
    if ($Condition) { $Script:Passed++; Write-Host "  [ok]    $Name" }
    else { $Script:Failures.Add("$Name $Detail"); Write-Host "  [FALHA] $Name $Detail" -ForegroundColor Red }
}

function Assert-Equal($Expected, $Actual, [string]$Name, [string]$Output = '') {
    $detail = "(esperado: $Expected; obtido: $Actual)"
    if ($Expected -ne $Actual -and $Output) { $detail += "`n" + $Output }
    Assert-True ($Expected -eq $Actual) $Name $detail
}

function Write-Section([string]$Title) { Write-Host ''; Write-Host "== $Title" -ForegroundColor Cyan }

function New-TempDir([string]$Name) {
    $d = Join-Path $TempRoot $Name
    [void][IO.Directory]::CreateDirectory($d)
    return $d
}

function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    & $Exe @Arguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Falha: $Exe $($Arguments -join ' ')" }
}

function Invoke-GitT([string]$Dir, [string[]]$Arguments) {
    Invoke-Native 'git' (@('-C', $Dir, '-c', 'user.name=teste', '-c', 'user.email=teste@exemplo.invalid', '-c', 'core.autocrlf=false') + $Arguments)
}

function Get-GitText([string]$Dir, [string[]]$Arguments) {
    $out = & git -C $Dir @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Falha: git $($Arguments -join ' ')" }
    return (@($out) -join "`n").Trim()
}

function Invoke-Ca([string]$CatalogDir, [string[]]$Arguments, [string[]]$InputLines = @()) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Get-Process -Id $PID).Path
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $CatalogDir 'copilot-agents.ps1')) + $Arguments
    $psi.Arguments = (($all | ForEach-Object { if ($_ -match '[\s"]' -or $_ -eq '') { '"' + $_ + '"' } else { $_ } }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    $psi.StandardOutputEncoding = $oem
    $psi.StandardErrorEncoding = $oem
    $p = [System.Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    foreach ($l in $InputLines) { $p.StandardInput.WriteLine($l) }
    $p.StandardInput.Close()
    if (-not $p.WaitForExit(180000)) { $p.Kill(); throw "Tempo esgotado: $($Arguments -join ' ')" }
    $p.WaitForExit()
    return [pscustomobject]@{ Code = $p.ExitCode; Out = ($outTask.Result + $errTask.Result) }
}

function Get-Sha([string]$Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($Path))) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

# Retorna caminho relativo -> "hash|LastWriteTimeUtc.Ticks" de todos os arquivos sob a pasta.
function Get-Snapshot([string]$Dir) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $Dir)) { return $map }
    foreach ($f in (Get-ChildItem -LiteralPath $Dir -Recurse -File -Force)) {
        $rel = $f.FullName.Substring($Dir.Length).TrimStart('\')
        $map[$rel] = (Get-Sha $f.FullName) + '|' + $f.LastWriteTimeUtc.Ticks
    }
    return $map
}

function Test-SameSnapshot([hashtable]$A, [hashtable]$B) {
    if ($A.Count -ne $B.Count) { return $false }
    foreach ($k in $A.Keys) { if (-not $B.ContainsKey($k) -or $A[$k] -ne $B[$k]) { return $false } }
    return $true
}

function Write-TextFile([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, $Utf8)
}

function Read-Lock([string]$Project) {
    return ([IO.File]::ReadAllText((Join-Path $Project $LockRel), $Utf8) | ConvertFrom-Json)
}

# Cria remoto bare, clone de trabalho (seed) e clone do usuário (catalog) com a versão atual do repositório.
function New-Env([string]$Name, [scriptblock]$PrepareSeed) {
    $base = New-TempDir $Name
    $seed = Join-Path $base 'seed'
    $remote = Join-Path $base 'remote.git'
    $catalog = Join-Path $base 'catalogo'
    [void][IO.Directory]::CreateDirectory($seed)
    foreach ($item in 'VERSION', 'CHANGELOG.md', 'README.md', 'copilot-agents.ps1', '.gitattributes', 'templates') {
        Copy-Item -LiteralPath (Join-Path $RepoRoot $item) -Destination $seed -Recurse -Force
    }
    if ($PrepareSeed) { & $PrepareSeed $seed }
    Invoke-Native 'git' @('init', '-q', '--bare', '-b', 'main', $remote)
    Invoke-Native 'git' @('init', '-q', '-b', 'main', $seed)
    Invoke-GitT $seed @('add', '-A')
    Invoke-GitT $seed @('commit', '-q', '-m', 'versao inicial')
    Invoke-GitT $seed @('remote', 'add', 'origin', $remote)
    Invoke-GitT $seed @('push', '-q', 'origin', 'main')
    Invoke-Native 'git' @('clone', '-q', $remote, $catalog)
    return [pscustomobject]@{ Base = $base; Seed = $seed; Remote = $remote; Catalog = $catalog }
}

function Publish-RemoteVersion($Env, [string]$Version, [scriptblock]$Change) {
    & $Change $Env.Seed
    [IO.File]::WriteAllText((Join-Path $Env.Seed 'VERSION'), "$Version`n", $Utf8)
    $changelog = Join-Path $Env.Seed 'CHANGELOG.md'
    $text = [IO.File]::ReadAllText($changelog, $Utf8)
    $text = $text -replace '(?m)^## \[', "## [$Version] - 2027-01-01`n`n### Alterado`n`n- Mudança simulada para teste ($Version).`n`n## ["
    [IO.File]::WriteAllText($changelog, $text, $Utf8)
    Invoke-GitT $Env.Seed @('add', '-A')
    Invoke-GitT $Env.Seed @('commit', '-q', '-m', "versao $Version")
    Invoke-GitT $Env.Seed @('push', '-q', 'origin', 'main')
}

function Add-Line([string]$Path, [string]$Line) {
    $text = [IO.File]::ReadAllText($Path, $Utf8)
    [IO.File]::WriteAllText($Path, $text + $Line + "`n", $Utf8)
}

function Test-Installed([string]$Project, [string[]]$Agents) {
    foreach ($a in $Agents) { if (-not (Test-Path -LiteralPath (Join-Path $Project ".github\agents\$a.agent.md"))) { return $false } }
    foreach ($p in $PromptNames) { if (-not (Test-Path -LiteralPath (Join-Path $Project ".github\prompts\$p.prompt.md"))) { return $false } }
    foreach ($m in $MemoryNames) { if (-not (Test-Path -LiteralPath (Join-Path $Project ".github\copilot-agents\memoria\$m.md"))) { return $false } }
    $docsExpected = $Agents -contains 'documentador'
    foreach ($d in $DocNames) { if ((Test-Path -LiteralPath (Join-Path $Project "docs\projeto\$d.md")) -ne $docsExpected) { return $false } }
    return (Test-Path -LiteralPath (Join-Path $Project $LockRel))
}

function New-Junction([string]$Link, [string]$Target) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Link))
    & cmd.exe /c mklink /J "$Link" "$Target" | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# ---------------------------------------------------------------- cenários

try {
    Write-Host "PowerShell $($PSVersionTable.PSVersion) | temporário: $TempRoot"
    $envA = New-Env 'a'
    $cat = $envA.Catalog

    Write-Section '1. Instalação em projeto vazio e em projeto existente'
    $empty = New-TempDir 'proj-vazio'
    $r = Invoke-Ca $cat @('install', '-Project', $empty)
    Assert-Equal 0 $r.Code 'install em projeto vazio retorna 0' $r.Out
    Assert-True (Test-Installed $empty $AgentNames) 'todos os perfis, prompts, memória, documentação e lock instalados'

    $existing = New-TempDir 'proj-existente'
    Write-TextFile (Join-Path $existing 'src\app.txt') "aplicacao de exemplo`n"
    Write-TextFile (Join-Path $existing '.github\copilot-instructions.md') "instrucoes do projeto`n"
    Write-TextFile (Join-Path $existing '.github\workflows\ci.yml') "name: ci`n"
    Write-TextFile (Join-Path $existing '.github\agents\meu-agente.agent.md') "---`ndescription: agente do projeto`n---`n"
    $before = Get-Snapshot $existing
    $r = Invoke-Ca $cat @('install', '-Project', $existing)
    Assert-Equal 0 $r.Code 'install em projeto existente retorna 0' $r.Out
    Assert-True (Test-Installed $existing $AgentNames) 'catálogo instalado no projeto existente'
    $after = Get-Snapshot $existing
    $untouched = $true
    foreach ($k in $before.Keys) { if ($after[$k] -ne $before[$k]) { $untouched = $false } }
    Assert-True $untouched 'arquivos preexistentes (incluindo copilot-instructions.md) intactos'
    $lock = Read-Lock $existing
    Assert-True (-not ($lock.files.PSObject.Properties.Name -match 'meu-agente|memoria|copilot-instructions')) 'lock não inclui memória nem arquivos não gerenciados'
    Assert-Equal 1 $lock.schema 'lock com esquema 1'
    Assert-True ($lock.revision -match '^[0-9a-f]{40}$') 'lock registra a revisão de origem'
    Assert-Equal 11 @($lock.files.PSObject.Properties).Count 'lock registra 7 perfis e 4 prompts'
    Assert-True (-not ($lock.files.PSObject.Properties.Name -match '^docs/')) 'lock não inclui a documentação do projeto'
    Assert-Equal 'agente do projeto' ((Get-Content -LiteralPath (Join-Path $existing '.github\agents\meu-agente.agent.md'))[1] -replace '^description: ', '') 'agente não gerenciado preservado'

    Write-Section '1b. Seleção parcial de perfis'
    $partial = New-TempDir 'proj-parcial'
    $r = Invoke-Ca $cat @('install', '-Project', $partial, '-Agent', 'po,qa')
    Assert-Equal 0 $r.Code 'install -Agent po,qa retorna 0' $r.Out
    Assert-True ((Test-Path (Join-Path $partial '.github\agents\po.agent.md')) -and (Test-Path (Join-Path $partial '.github\agents\qa.agent.md'))) 'perfis selecionados instalados'
    Assert-True (-not (Test-Path (Join-Path $partial '.github\agents\tl.agent.md'))) 'perfis não selecionados ausentes'
    Assert-True (Test-Installed $partial @('po', 'qa')) 'todos os prompts e toda a memória instalados no subconjunto, sem docs/projeto'
    Assert-True ($r.Out -match 'analisar-projeto' -and $r.Out -match '-Agent tl') 'orienta instalar o TL antes de /analisar-projeto'
    Assert-Equal 'po,qa' ((@((Read-Lock $partial).agents) | Sort-Object) -join ',') 'lock registra somente o subconjunto'

    Write-Section '2. Memória instalada é apenas estrutural'
    foreach ($m in $MemoryNames) {
        $tpl = Join-Path $RepoRoot "templates\memoria\$m.md"
        $inst = Join-Path $empty ".github\copilot-agents\memoria\$m.md"
        Assert-Equal (Get-Sha $tpl) (Get-Sha $inst) "memória $m.md idêntica ao modelo"
        $lines = [IO.File]::ReadAllLines($tpl, $Utf8)
        $bad = @()
        foreach ($line in $lines) {
            if ($m -eq 'README') {
                if ($line -match '^- \*\*[^*]+:\*\*\s*\S') { $bad += $line }
            } elseif (-not ($line -match '^\s*$' -or $line -match '^#{1,6} ' -or $line -match '^<!--.*-->$' -or $line -match '^- \*\*[^*]+:\*\*\s*$')) {
                $bad += $line
            }
        }
        Assert-True ($bad.Count -eq 0) "modelo $m.md sem conteúdo de projeto" ($bad -join ' | ')
    }

    foreach ($d in $DocNames) {
        $tpl = Join-Path $RepoRoot "templates\documentacao\$d.md"
        Assert-Equal (Get-Sha $tpl) (Get-Sha (Join-Path $empty "docs\projeto\$d.md")) "documentação $d.md idêntica ao modelo"
        $bad = @()
        foreach ($line in [IO.File]::ReadAllLines($tpl, $Utf8)) {
            if (-not ($line -match '^\s*$' -or $line -match '^#{1,6} ' -or $line -match '^<!--.*-->$' -or $line -match '^- \*\*[^*]+:\*\*\s*$' -or $line -match '^- \[[^\]]+\]\([a-z0-9/._-]+\.md\)$')) { $bad += $line }
        }
        Assert-True ($bad.Count -eq 0) "modelo de documentação $d.md sem conteúdo de projeto" ($bad -join ' | ')
    }
    Assert-True ((Test-Path (Join-Path $empty 'docs\projeto\negocio')) -and (Test-Path (Join-Path $empty 'docs\projeto\tecnico'))) 'documentação separada em parte de negócio e parte técnica'

    Write-Section '3. Reinstalação idempotente'
    $snap = Get-Snapshot (Join-Path $empty '.github')
    Start-Sleep -Milliseconds 1100
    $r = Invoke-Ca $cat @('install', '-Project', $empty)
    Assert-Equal 0 $r.Code 'reinstalação retorna 0' $r.Out
    Assert-True (Test-SameSnapshot $snap (Get-Snapshot (Join-Path $empty '.github'))) 'bytes e datas de modificação (incluindo o lock) inalterados'
    Remove-Item -LiteralPath (Join-Path $empty '.github\agents\qa.agent.md')
    Remove-Item -LiteralPath (Join-Path $empty '.github\copilot-agents\memoria\backlog.md')
    $r = Invoke-Ca $cat @('status', '-Project', $empty)
    Assert-True ($r.Code -eq 0 -and $r.Out -match 'ausente\s+\.github/agents/qa\.agent\.md' -and $r.Out -match 'ausente\s+\.github/copilot-agents/memoria/backlog\.md') 'status mostra ausências de perfil e memória' $r.Out
    $r = Invoke-Ca $cat @('install', '-Project', $empty)
    Assert-True ($r.Code -eq 0 -and (Test-Path (Join-Path $empty '.github\agents\qa.agent.md')) -and (Test-Path (Join-Path $empty '.github\copilot-agents\memoria\backlog.md'))) 'reinstalação restaura ausências'
    $crlfFile = Join-Path $empty '.github\agents\po.agent.md'
    [IO.File]::WriteAllText($crlfFile, ([IO.File]::ReadAllText($crlfFile, $Utf8) -replace "`n", "`r`n"), $Utf8)
    $snap = Get-Snapshot (Join-Path $empty '.github')
    $r = Invoke-Ca $cat @('status', '-Project', $empty)
    Assert-True ($r.Out -match 'ok\s+\.github/agents/po\.agent\.md') 'arquivo convertido para CRLF (core.autocrlf) não é tratado como modificado' $r.Out
    $r = Invoke-Ca $cat @('install', '-Project', $empty)
    Assert-True ($r.Code -eq 0 -and (Test-SameSnapshot $snap (Get-Snapshot (Join-Path $empty '.github')))) 'reinstalação não reescreve arquivo apenas convertido para CRLF' $r.Out

    Write-Section '4. Conflitos preexistentes e modificados são preservados'
    $conf = New-TempDir 'proj-conflito'
    $custom = "---`ndescription: po personalizado`n---`nconteudo local`n"
    Write-TextFile (Join-Path $conf '.github\agents\po.agent.md') $custom
    $r = Invoke-Ca $cat @('install', '-Project', $conf)
    Assert-Equal 3 $r.Code 'install com arquivo preexistente retorna 3' $r.Out
    Assert-Equal $custom ([IO.File]::ReadAllText((Join-Path $conf '.github\agents\po.agent.md'), $Utf8)) 'arquivo preexistente preservado'
    Assert-True (-not ((Read-Lock $conf).files.PSObject.Properties.Name -contains '.github/agents/po.agent.md')) 'conflito não é adotado no lock'
    $tlPath = Join-Path $conf '.github\agents\tl.agent.md'
    $tlLockHash = (Read-Lock $conf).files.'.github/agents/tl.agent.md'
    Add-Line $tlPath 'ajuste local'
    $modHash = Get-Sha $tlPath
    $r = Invoke-Ca $cat @('install', '-Project', $conf)
    Assert-True ($r.Code -eq 3 -and (Get-Sha $tlPath) -eq $modHash) 'arquivo gerenciado modificado preservado na reinstalação' $r.Out
    Assert-Equal $tlLockHash (Read-Lock $conf).files.'.github/agents/tl.agent.md' 'lock mantém o hash original do arquivo modificado'
    $r = Invoke-Ca $cat @('status', '-Project', $conf)
    Assert-True ($r.Out -match 'modificado\s+\.github/agents/tl\.agent\.md') 'status mostra arquivo modificado' $r.Out
    $snap = Get-Snapshot $conf
    $r = Invoke-Ca $cat @('install', '-Project', $conf, '-Force') @('n')
    Assert-True ($r.Code -eq 3 -and (Test-SameSnapshot $snap (Get-Snapshot $conf))) 'install -Force recusado não altera arquivos' $r.Out
    $r = Invoke-Ca $cat @('install', '-Project', $conf, '-Force')
    Assert-True ($r.Code -eq 3 -and (Test-SameSnapshot $snap (Get-Snapshot $conf))) 'install -Force sem resposta não altera arquivos' $r.Out
    $r = Invoke-Ca $cat @('install', '-Project', $conf, '-Force') @('s')
    Assert-Equal 0 $r.Code 'install -Force confirmado retorna 0' $r.Out
    Assert-Equal (Get-Sha (Join-Path $RepoRoot 'templates\agents\po.agent.md')) (Get-Sha (Join-Path $conf '.github\agents\po.agent.md')) 'conflito substituído somente após confirmação'
    Assert-Equal (Get-Sha (Join-Path $RepoRoot 'templates\agents\tl.agent.md')) (Get-Sha $tlPath) 'arquivo modificado substituído após confirmação'

    Write-Section '9. Recusa de nomes inválidos, opções inválidas, escapes e links/junções'
    $inv = New-TempDir 'proj-invalido'
    foreach ($bad in @('../tl', '..\tl', 'PO', 'desconhecido', 'po;tl', '')) {
        $r = Invoke-Ca $cat @('install', '-Project', $inv, '-Agent', $bad)
        Assert-Equal 2 $r.Code "nome de agente '$bad' recusado"
    }
    Assert-Equal 0 @(Get-ChildItem -LiteralPath $inv -Force).Count 'nomes inválidos não gravam nada'
    $r = Invoke-Ca $cat @('install', '-Project', $inv, '-Check'); Assert-Equal 2 $r.Code 'opção -Check recusada em install'
    $r = Invoke-Ca $cat @('update', '-Project', $inv, '-Agent', 'po'); Assert-Equal 2 $r.Code 'opção -Agent recusada em update'
    $r = Invoke-Ca $cat @('update', '-Project', $inv, '-Check', '-Yes'); Assert-Equal 2 $r.Code '-Check com -Yes recusado'
    $r = Invoke-Ca $cat @('remover', '-Project', $inv); Assert-Equal 2 $r.Code 'comando desconhecido recusado'
    $r = Invoke-Ca $cat @('install', '-Project', (Join-Path $TempRoot 'nao-existe')); Assert-Equal 2 $r.Code 'pasta de projeto inexistente recusada'

    $outside = New-TempDir 'fora-do-projeto'
    $j1 = New-TempDir 'proj-juncao-github'
    if (New-Junction (Join-Path $j1 '.github') $outside) {
        $r = Invoke-Ca $cat @('install', '-Project', $j1)
        Assert-True ($r.Code -eq 1 -and @(Get-ChildItem -LiteralPath $outside -Force -Recurse).Count -eq 0) 'junção em .github recusada sem gravar no destino' $r.Out
    } else { Assert-True $false 'criar junção para o teste' }
    $j2 = New-TempDir 'proj-juncao-agents'
    if (New-Junction (Join-Path $j2 '.github\agents') $outside) {
        $r = Invoke-Ca $cat @('install', '-Project', $j2)
        Assert-True ($r.Code -eq 1 -and @(Get-ChildItem -LiteralPath $outside -Force -Recurse).Count -eq 0) 'junção em .github\agents recusada sem gravar no destino' $r.Out
    } else { Assert-True $false 'criar junção para o teste' }
    $j3 = New-TempDir 'proj-juncao-docs'
    if (New-Junction (Join-Path $j3 'docs') $outside) {
        $r = Invoke-Ca $cat @('install', '-Project', $j3)
        Assert-True ($r.Code -eq 1 -and @(Get-ChildItem -LiteralPath $outside -Force -Recurse).Count -eq 0) 'junção em docs recusada sem gravar no destino' $r.Out
    } else { Assert-True $false 'criar junção para o teste' }
    $realProj = New-TempDir 'proj-real'
    $linkProj = Join-Path $TempRoot 'proj-link'
    if (New-Junction $linkProj $realProj) {
        $r = Invoke-Ca $cat @('install', '-Project', $linkProj)
        Assert-True ($r.Code -eq 1 -and @(Get-ChildItem -LiteralPath $realProj -Force).Count -eq 0) 'projeto acessado por junção recusado' $r.Out
    } else { Assert-True $false 'criar junção para o teste' }
    $symProj = New-TempDir 'proj-symlink'
    $symOk = $false
    try {
        [void][IO.Directory]::CreateDirectory((Join-Path $symProj '.github\agents'))
        New-Item -ItemType SymbolicLink -Path (Join-Path $symProj '.github\agents\po.agent.md') -Target (Join-Path $outside 'alvo.md') -ErrorAction Stop | Out-Null
        $symOk = $true
    } catch { Write-Host '  [info]  link simbólico de arquivo não testado: sem privilégio para criar links simbólicos neste ambiente' }
    if ($symOk) {
        $r = Invoke-Ca $cat @('install', '-Project', $symProj)
        Assert-True ($r.Code -eq 1 -and -not (Test-Path (Join-Path $outside 'alvo.md'))) 'link simbólico de arquivo recusado' $r.Out
    }
    $escape = New-TempDir 'proj-escape'
    Write-TextFile (Join-Path $escape $LockRel) ('{"schema":1,"version":"1.0.0","revision":"desconhecida","installedAt":"2026-01-01T00:00:00+00:00","agents":["po"],"files":{".github/agents/../../fora.agent.md":"' + ('0' * 64) + '"}}')
    $r = Invoke-Ca $cat @('update', '-Project', $escape, '-Check')
    Assert-True ($r.Code -eq 1 -and $r.Out -match 'Arquivo de controle') 'lock com caminho de escape é rejeitado pelo update' $r.Out
    $r = Invoke-Ca $cat @('install', '-Project', $escape, '-Agent', 'po')
    Assert-True ($r.Code -eq 0 -and -not (Test-Path (Join-Path $TempRoot 'fora.agent.md'))) 'install ignora lock inválido e não grava fora do projeto' $r.Out

    Write-Section '6, 7, 8 e 5. Atualização com remoto local simulado'
    $envU = New-Env 'u' {
        param($seed)
        Write-TextFile (Join-Path $seed 'VERSION') "1.1.0`n"
        $changelog = Join-Path $seed 'CHANGELOG.md'
        $text = [IO.File]::ReadAllText($changelog, $Utf8)
        Write-TextFile $changelog ($text -replace '(?ms)^## \[1\.2\.0\].*?(?=^## \[)', '')
        foreach ($a in $AgentNames) {
            $path = Join-Path $seed "templates\agents\$a.agent.md"
            $text = [IO.File]::ReadAllText($path, $Utf8)
            Write-TextFile $path ($text -replace '(?ms)^## Formato da resposta\r?\n.*?(?=^## |\z)', '')
        }
    }
    $catU = $envU.Catalog
    $projU = New-TempDir 'proj-update'
    $projSub = New-TempDir 'proj-update-subset'
    $projBlock = New-TempDir 'proj-update-bloqueio'
    Assert-Equal 0 (Invoke-Ca $catU @('install', '-Project', $projU)).Code 'instalação base para update'
    Assert-Equal 0 (Invoke-Ca $catU @('install', '-Project', $projSub, '-Agent', 'po')).Code 'instalação base parcial para update'
    Assert-Equal 0 (Invoke-Ca $catU @('install', '-Project', $projBlock)).Code 'instalação base para bloqueios'
    $r = Invoke-Ca $catU @('update', '-Project', $projU, '-Check')
    Assert-Equal 0 $r.Code 'update -Check sem novidade retorna 0' $r.Out
    $r = Invoke-Ca $catU @('update', '-Project', (New-TempDir 'proj-sem-instalacao'), '-Check')
    Assert-Equal 1 $r.Code 'update -Check com falha retorna código distinto (1)'

    $negocio = Join-Path $projU '.github\copilot-agents\memoria\negocio.md'
    Add-Line $negocio 'Visao: sistema de exemplo ficticio.'
    $negocioHash = Get-Sha $negocio
    $userAgent = Join-Path $projU '.github\agents\meu-agente.agent.md'
    Write-TextFile $userAgent "---`ndescription: agente local`n---`n"
    Write-TextFile (Join-Path $projBlock '.github\prompts\novo-comando.prompt.md') "conteudo local nao gerenciado`n"
    Add-Line (Join-Path $projBlock '.github\agents\tl.agent.md') 'ajuste local'
    Remove-Item -LiteralPath (Join-Path $projU '.github\copilot-agents\memoria\estudos.md')
    $regras = Join-Path $projU 'docs\projeto\negocio\regras-de-negocio.md'
    Add-Line $regras '- RN-1: pedido ficticio precisa de descricao.'
    $regrasHash = Get-Sha $regras
    Remove-Item -LiteralPath (Join-Path $projU 'docs\projeto\tecnico\operacao.md')
    $r = Invoke-Ca $catU @('status', '-Project', $projU)
    Assert-True ($r.Out -match 'preenchida\s+docs/projeto/negocio/regras-de-negocio\.md' -and $r.Out -match 'ausente\s+docs/projeto/tecnico/operacao\.md') 'status mostra documentação preenchida e ausente' $r.Out

    Publish-RemoteVersion $envU '1.2.0' {
        param($seed)
        Copy-Item -Path (Join-Path $RepoRoot 'templates\agents\*.agent.md') -Destination (Join-Path $seed 'templates\agents') -Force
        Add-Line (Join-Path $seed 'templates\memoria\negocio.md') '## Seção nova do modelo'
        Add-Line (Join-Path $seed 'templates\documentacao\negocio\regras-de-negocio.md') '## Seção nova do modelo'
        Write-TextFile (Join-Path $seed 'templates\prompts\novo-comando.prompt.md') "---`nname: novo-comando`ndescription: Comando novo de teste`nagent: po`n---`nCorpo do comando novo.`n"
    }
    $remoteHead = Get-GitText $envU.Seed @('rev-parse', 'HEAD')
    $headBefore = Get-GitText $catU @('rev-parse', 'HEAD')
    $snapU = Get-Snapshot $projU

    $r = Invoke-Ca $catU @('update', '-Project', $projU, '-Check')
    Assert-Equal 10 $r.Code 'update -Check com novidade retorna 10' $r.Out
    Assert-True ($r.Out -match '1\.2\.0' -and $r.Out -match 'po\.agent\.md' -and $r.Out -match 'novo-comando' -and $r.Out -match 'Mudança simulada') 'lista mudanças e notas do changelog' $r.Out
    Assert-True ($r.Out -match 'memoria/negocio\.md') 'informa mudança de modelo de memória não aplicada' $r.Out
    Assert-True ($r.Out -match 'docs/projeto/negocio/regras-de-negocio\.md' -and $r.Out -match 'criar \(documentação\): docs/projeto/tecnico/operacao\.md') 'informa modelo de documentação não aplicado e documentação ausente a criar' $r.Out
    Assert-True ((Test-SameSnapshot $snapU (Get-Snapshot $projU)) -and (Get-GitText $catU @('rev-parse', 'HEAD')) -eq $headBefore) 'update -Check não grava no projeto nem altera o checkout'

    $r = Invoke-Ca $catU @('update', '-Project', $projU) @('n')
    Assert-Equal 4 $r.Code 'update recusado retorna 4' $r.Out
    Assert-True ((Test-SameSnapshot $snapU (Get-Snapshot $projU)) -and (Get-GitText $catU @('rev-parse', 'HEAD')) -eq $headBefore) 'recusa não altera projeto nem checkout'
    $r = Invoke-Ca $catU @('update', '-Project', $projU)
    Assert-True ($r.Code -eq 4 -and (Test-SameSnapshot $snapU (Get-Snapshot $projU))) 'sem resposta equivale a recusa'

    $lockBefore = Read-Lock $projU
    Assert-Equal '1.1.0' $lockBefore.version 'projeto instalado na versão anterior'
    Assert-True ([IO.File]::ReadAllText((Join-Path $projU '.github\agents\po.agent.md'), $Utf8) -notmatch '(?m)^## Formato da resposta$') 'perfil instalado ainda não tem o formato novo'
    $r = Invoke-Ca $catU @('update', '-Project', $projU) @('s')
    Assert-Equal 0 $r.Code 'update aceito retorna 0' $r.Out
    Assert-Equal $remoteHead (Get-GitText $catU @('rev-parse', 'HEAD')) 'clone avançado por fast-forward até a revisão aprovada'
    foreach ($a in $AgentNames) {
        Assert-Equal (Get-Sha (Join-Path $RepoRoot "templates\agents\$a.agent.md")) (Get-Sha (Join-Path $projU ".github\agents\$a.agent.md")) "update aplica o novo perfil $a"
    }
    Assert-True (Test-Path (Join-Path $projU '.github\prompts\novo-comando.prompt.md')) 'prompt novo do catálogo criado'
    Assert-Equal $negocioHash (Get-Sha $negocio) 'memória preenchida preservada no update'
    Assert-True (Test-Path (Join-Path $projU '.github\copilot-agents\memoria\estudos.md')) 'memória ausente criada no update'
    Assert-True (Test-Path $userAgent) 'arquivo não gerenciado preservado no update'
    Assert-Equal $regrasHash (Get-Sha $regras) 'documentação preenchida preservada no update'
    Assert-True (Test-Path (Join-Path $projU 'docs\projeto\tecnico\operacao.md')) 'documentação ausente criada no update'
    $lockAfter = Read-Lock $projU
    Assert-True ($lockAfter.version -eq '1.2.0' -and $lockAfter.revision -eq $remoteHead) 'lock com nova versão e revisão'
    $changedOnly = $true
    foreach ($k in $snapU.Keys) {
        $isManaged = $k -eq $LockRel -or $k -match '^\.github\\agents\\(analista|dev-backend|dev-frontend|documentador|po|qa|tl)\.agent\.md$'
        $now = (Get-Snapshot $projU)[$k]
        if (-not $isManaged -and $now -ne $snapU[$k]) { $changedOnly = $false }
    }
    Assert-True $changedOnly 'aceite troca somente conteúdo gerenciado e o lock'
    Assert-True (-not ($lockAfter.files.PSObject.Properties.Name -match 'memoria')) 'lock continua sem memória'
    $r = Invoke-Ca $catU @('update', '-Project', $projU, '-Check')
    Assert-Equal 0 $r.Code 'após atualizar, update -Check retorna 0' $r.Out
    $snapAgain = Get-Snapshot $projU
    $r = Invoke-Ca $catU @('install', '-Project', $projU)
    Assert-True ($r.Code -eq 0 -and (Test-SameSnapshot $snapAgain (Get-Snapshot $projU))) 'reinstalação após update preserva memória, documentação e lock'

    $r = Invoke-Ca $catU @('update', '-Project', $projSub, '-Check')
    Assert-True ($r.Out -match 'não instalados' -and $r.Out -match 'documentador' -and $r.Out -match '-Agent ') 'update informa perfis do catálogo não instalados' $r.Out
    $r = Invoke-Ca $catU @('update', '-Project', $projSub, '-Yes')
    Assert-Equal 0 $r.Code 'update -Yes do subconjunto retorna 0' $r.Out
    Assert-Equal (Get-Sha (Join-Path $RepoRoot 'templates\agents\po.agent.md')) (Get-Sha (Join-Path $projSub '.github\agents\po.agent.md')) 'update aplica o novo formato ao perfil selecionado'
    Assert-True (-not (Test-Path (Join-Path $projSub '.github\agents\tl.agent.md')) -and ((@((Read-Lock $projSub).agents)) -join ',') -eq 'po') 'update preserva o subconjunto instalado'
    Assert-True (-not (Test-Path (Join-Path $projSub 'docs'))) 'update sem documentador não cria docs/projeto'

    Write-Section '8b. Bloqueios e confirmação separada de -Force'
    $tlBlock = Join-Path $projBlock '.github\agents\tl.agent.md'
    $tlBlockHash = Get-Sha $tlBlock
    $unmanaged = Join-Path $projBlock '.github\prompts\novo-comando.prompt.md'
    $r = Invoke-Ca $catU @('update', '-Project', $projBlock, '-Yes')
    Assert-Equal 3 $r.Code 'update -Yes com arquivo modificado retorna 3' $r.Out
    Assert-True ((Get-Sha $tlBlock) -eq $tlBlockHash -and ([IO.File]::ReadAllText($unmanaged) -match 'nao gerenciado')) 'modificado e não gerenciado preservados'
    $lockB = Read-Lock $projBlock
    Assert-True (-not ($lockB.files.PSObject.Properties.Name -contains '.github/prompts/novo-comando.prompt.md') -and $lockB.files.'.github/agents/tl.agent.md' -ne $tlBlockHash) 'conteúdo bloqueado não é registrado como aplicado'
    $r = Invoke-Ca $catU @('update', '-Project', $projBlock, '-Yes', '-Force')
    Assert-True ($r.Code -eq 3 -and (Get-Sha $tlBlock) -eq $tlBlockHash -and $r.Out -match 'não é dispensada por -Yes') '-Yes não dispensa a confirmação de -Force' $r.Out
    $r = Invoke-Ca $catU @('update', '-Project', $projBlock, '-Yes', '-Force') @('n')
    Assert-True ($r.Code -eq 3 -and (Get-Sha $tlBlock) -eq $tlBlockHash) 'confirmação de -Force recusada preserva o arquivo'
    $r = Invoke-Ca $catU @('update', '-Project', $projBlock, '-Yes', '-Force') @('s')
    Assert-Equal 3 $r.Code 'update -Force não adota arquivo não gerenciado (retorna 3)' $r.Out
    Assert-Equal (Get-Sha (Join-Path $envU.Seed 'templates\agents\tl.agent.md')) (Get-Sha $tlBlock) 'arquivo modificado substituído após confirmação separada'
    Assert-True ([IO.File]::ReadAllText($unmanaged) -match 'nao gerenciado') 'arquivo não gerenciado continua preservado'

    Write-Section '6b. Validações do clone do catálogo'
    $envV = New-Env 'v'
    $projV = New-TempDir 'proj-clone'
    Assert-Equal 0 (Invoke-Ca $envV.Catalog @('install', '-Project', $projV)).Code 'instalação base'
    Publish-RemoteVersion $envV '1.2.1' { param($seed) Add-Line (Join-Path $seed 'templates\agents\qa.agent.md') 'Linha 1.0.1.' }
    Add-Line (Join-Path $envV.Catalog 'README.md') 'alteracao local no clone'
    $snapV = Get-Snapshot $projV
    $r = Invoke-Ca $envV.Catalog @('update', '-Project', $projV, '-Yes')
    Assert-True ($r.Code -eq 1 -and (Test-SameSnapshot $snapV (Get-Snapshot $projV))) 'clone com alterações locais bloqueia o update sem alterar o projeto' $r.Out
    Invoke-GitT $envV.Catalog @('checkout', '-q', '--', 'README.md')
    Invoke-GitT $envV.Catalog @('checkout', '-q', '-b', 'outro')
    $r = Invoke-Ca $envV.Catalog @('update', '-Project', $projV, '-Yes')
    Assert-True ($r.Code -eq 1 -and (Test-SameSnapshot $snapV (Get-Snapshot $projV))) 'clone fora de main bloqueia o update' $r.Out
    Invoke-GitT $envV.Catalog @('checkout', '-q', 'main')
    $r = Invoke-Ca $envV.Catalog @('update', '-Project', $projV, '-Yes')
    Assert-Equal 0 $r.Code 'update aplicado após regularizar o clone' $r.Out

    Write-Section '10. Formato dos perfis e prompts'
    $agentFiles = @(Get-ChildItem (Join-Path $RepoRoot 'templates\agents') -File | ForEach-Object { $_.Name -replace '\.agent\.md$', '' } | Sort-Object)
    Assert-Equal ($AgentNames -join ',') ($agentFiles -join ',') 'conjunto de perfis esperado'
    $promptFiles = @(Get-ChildItem (Join-Path $RepoRoot 'templates\prompts') -File | ForEach-Object { $_.Name -replace '\.prompt\.md$', '' } | Sort-Object)
    Assert-Equal ($PromptNames -join ',') ($promptFiles -join ',') 'conjunto de prompts esperado'
    function Get-Fm([string]$Path) {
        $text = [IO.File]::ReadAllText($Path, $Utf8)
        $m = [regex]::Match($text, '^---\n(.*?)\n---\n(.*)$', 'Singleline')
        if (-not $m.Success) { return $null }
        $h = @{}
        foreach ($l in $m.Groups[1].Value -split '\n') { if ($l -match '^([a-z-]+):\s*(.*)$') { $h[$Matches[1]] = $Matches[2].Trim().Trim('"') } }
        return [pscustomobject]@{ Fields = $h; Body = $m.Groups[2].Value; Text = $text }
    }
    foreach ($a in $AgentNames) {
        $fm = Get-Fm (Join-Path $RepoRoot "templates\agents\$a.agent.md")
        Assert-True ($null -ne $fm) "$a.agent.md tem frontmatter YAML"
        if (-not $fm) { continue }
        Assert-Equal $a $fm.Fields['name'] "${a}: name igual ao nome do arquivo"
        Assert-True ($fm.Fields['description'].Length -ge 20) "${a}: description preenchida"
        Assert-True ($fm.Fields['tools'] -match "^\[('[a-z/*]+'(, )?)+\]$") "${a}: tools em lista"
        Assert-True (@($fm.Fields.Keys | Where-Object { @('name', 'description', 'tools') -notcontains $_ }).Count -eq 0) "${a}: somente campos documentados"
        Assert-True ($fm.Body.Length -lt 30000) "${a}: corpo abaixo de 30.000 caracteres"
        Assert-True ($fm.Body -match 'memoria/README\.md' -and $fm.Body -match '15 linhas' -and $fm.Body -match '300 linhas' -and $fm.Body -match 'dados pessoais') "${a}: regras de memória e privacidade"
        Assert-True ($fm.Body -notmatch 'runSubagent|#tool:agent') "${a}: sem delegação a subagentes"
        $format = [regex]::Match($fm.Body, '(?ms)^## Formato da resposta\r?\n(.*?)(?=^## |\z)')
        Assert-True ($format.Success -and $format.Groups[1].Value -match '1 ou 2 frases' -and
            $format.Groups[1].Value -match 'caminho:linha' -and $format.Groups[1].Value -match 'Próximo passo:') "${a}: formato conciso com resultado, referências e próximo passo"
    }
    foreach ($a in 'dev-backend', 'dev-frontend') {
        $text = [IO.File]::ReadAllText((Join-Path $RepoRoot "templates\agents\$a.agent.md"), $Utf8)
        Assert-True ($text.TrimEnd().EndsWith('Próximo passo: acione o agente QA para o item <ID>')) "$a conclui com o encaminhamento ao QA"
    }
    $doc = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\agents\documentador.agent.md'), $Utf8)
    Assert-True ($doc.TrimEnd().EndsWith('Próximo passo: acione o agente PO para o aceite do item <ID>')) 'documentador conclui com o encaminhamento ao PO'
    foreach ($term in 'docs/projeto/negocio/regras-de-negocio.md', 'docs/projeto/tecnico/', 'depois que o QA aprova', 'Não altere código', 'Commit base', 'git diff') {
        Assert-True ($doc -match [regex]::Escape($term)) "documentador cobre '$term'"
    }
    $qaText = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\agents\qa.agent.md'), $Utf8)
    Assert-True ($qaText -match [regex]::Escape('Próximo passo: acione o agente documentador para o item <ID>')) 'QA encaminha a aprovação ao documentador'
    $poText = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\agents\po.agent.md'), $Utf8)
    Assert-True ($poText -match [regex]::Escape('QA → Documentador → PO') -and $poText -match 'documentacao\.md') 'PO só aceita depois da documentação'
    $expectAgent = @{ 'documentar-projeto' = 'documentador'; 'analisar-projeto' = 'tl'; 'iniciar-projeto' = 'analista'; 'estudar-tema' = 'analista' }
    foreach ($p in $PromptNames) {
        $fm = Get-Fm (Join-Path $RepoRoot "templates\prompts\$p.prompt.md")
        Assert-True ($null -ne $fm) "$p.prompt.md tem frontmatter YAML"
        if (-not $fm) { continue }
        Assert-Equal $p $fm.Fields['name'] "${p}: name igual ao nome do arquivo"
        Assert-Equal $expectAgent[$p] $fm.Fields['agent'] "${p}: vinculado ao agente correto"
        Assert-True ($fm.Fields['description'].Length -ge 20) "${p}: description preenchida"
        Assert-True (@($fm.Fields.Keys | Where-Object { @('name', 'description', 'agent', 'argument-hint') -notcontains $_ }).Count -eq 0) "${p}: somente campos documentados"
    }
    $analise = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\prompts\analisar-projeto.prompt.md'), $Utf8)
    foreach ($term in 'stack', 'estrutura', 'negócio', 'arquitetura', 'back-end', 'front-end', 'testes', 'cobertura', 'ferramentas', 'fatos', 'hipóteses', 'recomendações', 'Não altere código', 'PO', 'git diff', 'git status') {
        Assert-True ($analise -match [regex]::Escape($term)) "analisar-projeto cobre '$term'"
    }
    $inicio = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\prompts\iniciar-projeto.prompt.md'), $Utf8)
    foreach ($term in 'visão', 'público', 'regras', 'glossário', 'fluxos', 'premissas', 'perguntas em aberto', 'TL', 'PO') {
        Assert-True ($inicio -match [regex]::Escape($term)) "iniciar-projeto cobre '$term'"
    }
    $estudo = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\prompts\estudar-tema.prompt.md'), $Utf8)
    foreach ($term in 'resumo', 'fontes', 'data da consulta', 'recomendações', 'reaproveite') {
        Assert-True ($estudo -match [regex]::Escape($term)) "estudar-tema cobre '$term'"
    }

    $docPrompt = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\prompts\documentar-projeto.prompt.md'), $Utf8)
    foreach ($term in 'Parte de negócio', 'Parte técnica', 'regras de negócio', 'git diff', 'documentacao.md', 'Não altere código') {
        Assert-True ($docPrompt -match [regex]::Escape($term)) "documentar-projeto cobre '$term'"
    }

    foreach ($rel in 'templates\agents\documentador.agent.md', 'templates\prompts\documentar-projeto.prompt.md') {
        $txt = [IO.File]::ReadAllText((Join-Path $RepoRoot $rel), $Utf8)
        Assert-True ($txt -notmatch '(?<![/.\w])`memoria/') "$rel usa caminhos de memória a partir da raiz (.github/copilot-agents/memoria)"
    }
    Write-Section '11. Ausência de credenciais, tokens e dados pessoais'
    $patterns = [ordered]@{
        'token do GitHub'       = '(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,})'
        'chave AWS'             = 'AKIA[0-9A-Z]{16}'
        'chave privada'         = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
        'token Slack'           = 'xox[abprs]-[A-Za-z0-9-]{10,}'
        'segredo atribuído'     = '(?i)(senha|password|passwd|secret|token|api[_-]?key)\s*[:=]\s*[''"]?[A-Za-z0-9/+_\-]{8,}'
        'CPF'                   = '\b\d{3}\.\d{3}\.\d{3}-\d{2}\b'
        'telefone'              = '\(\d{2}\)\s?\d{4,5}-\d{4}'
        'pasta pessoal Windows' = '(?i)[a-z]:\\users\\(?!public\\)[^\\\s<>"]+'
        'pasta pessoal Unix'    = '/(home|Users)/[a-z][a-z0-9._-]+/'
    }
    $emailPattern = '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
    $samples = @{
        'token do GitHub'       = 'gh' + 'p_' + ('a' * 36)
        'chave AWS'             = 'AK' + 'IA' + ('B' * 16)
        'chave privada'         = '-----BEGIN RSA PRIVATE' + ' KEY-----'
        'token Slack'           = 'xo' + 'xb-' + ('1' * 12)
        'segredo atribuído'     = 'sen' + 'ha = ' + 'abcdefgh12'
        'CPF'                   = '123.456' + '.789-00'
        'telefone'              = '(11) 9123' + '4-5678'
        'pasta pessoal Windows' = 'C:' + '\Users\fulano\x'
        'pasta pessoal Unix'    = '/ho' + 'me/fulano/'
    }
    foreach ($name in $patterns.Keys) { Assert-True ($samples[$name] -match $patterns[$name]) "detector de $name funciona (controle positivo)" }
    Assert-True (('fulano' + '@' + 'empresa.com') -match $emailPattern -and ('fulano' + '@' + 'empresa.com') -notmatch '(@exemplo\.invalid$|@example\.(com|org)$|@users\.noreply\.github\.com$)') 'detector de e-mail funciona (controle positivo)'
    $allowedEmail = '(@exemplo\.invalid$|@example\.(com|org)$|@users\.noreply\.github\.com$)'
    $scanFiles = @(Get-ChildItem -LiteralPath $RepoRoot -Recurse -File -Force | Where-Object { $_.FullName -notmatch '\\\.git\\' })
    $scanFiles += @(Get-ChildItem -LiteralPath (Join-Path $empty '.github') -Recurse -File)
    foreach ($name in $patterns.Keys) {
        $hits = @($scanFiles | Where-Object { [IO.File]::ReadAllText($_.FullName, $Utf8) -match $patterns[$name] } | ForEach-Object { $_.FullName.Replace($RepoRoot, '.') })
        Assert-True ($hits.Count -eq 0) "nenhum(a) $name" ($hits -join ', ')
    }
    $emails = @()
    foreach ($f in $scanFiles) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f.FullName, $Utf8), $emailPattern)) {
            if ($m.Value -notmatch $allowedEmail) { $emails += "$($f.Name): $($m.Value)" }
        }
    }
    Assert-True ($emails.Count -eq 0) 'nenhum e-mail real' ($emails -join ', ')
}
catch {
    $Script:Failures.Add("Erro inesperado: $($_.Exception.Message) $($_.ScriptStackTrace)")
    Write-Host "Erro inesperado: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace
}
finally {
    if (-not $KeepTemp) { Remove-Item -LiteralPath $TempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "Resultado: $($Script:Passed) verificações aprovadas, $($Script:Failures.Count) falha(s)."
if ($Script:Failures.Count -gt 0) {
    foreach ($f in $Script:Failures) { Write-Host "  - $f" -ForegroundColor Red }
    exit 1
}
exit 0
