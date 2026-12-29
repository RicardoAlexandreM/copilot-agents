#Requires -Version 5.1
<#
.SYNOPSIS
    Instala e atualiza o catálogo de agentes do GitHub Copilot em um projeto.

.DESCRIPTION
    Comandos:
      list
      install -Project <caminho> [-Agent <nomes>] [-Force]
      status  -Project <caminho>
      update  -Project <caminho> [-Check] [-Yes] [-Force]

    Códigos de saída:
      0  sucesso (em update -Check: nenhuma atualização)
      1  erro
      2  argumentos inválidos
      3  concluído com conflitos ou bloqueios preservados
      4  atualização cancelada (nada foi alterado)
      10 update -Check: há atualização disponível
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command,
    [string]$Project,
    [string[]]$Agent,
    [switch]$Force,
    [switch]$Check,
    [switch]$Yes,
    # Parâmetros internos usados entre "update" e "aplicar-atualizacao".
    [string]$Revisao,
    [string]$Aprovados
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Script:CatalogRoot = $PSScriptRoot
$Script:NamePattern = '^[a-z0-9]+(-[a-z0-9]+)*$'
$Script:ManagedPattern = '^\.github/(agents/[a-z0-9]+(-[a-z0-9]+)*\.agent\.md|prompts/[a-z0-9]+(-[a-z0-9]+)*\.prompt\.md)$'
$Script:LockRel = '.github/copilot-agents/copilot-agents.lock.json'
$Script:MemRel = '.github/copilot-agents/memoria'
$Script:DocRel = 'docs/projeto'
$Script:DocAgent = 'documentador'
$Script:Utf8 = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------- utilitários

function Stop-Ca([int]$Code, [string]$Message) {
    $ex = New-Object System.Exception($Message)
    $ex.Data['caExit'] = $Code
    throw $ex
}

function Write-Info([string]$Message) { Write-Host $Message }

# Hash SHA-256 do conteúdo com finais de linha normalizados (CRLF -> LF), para que
# conversões automáticas do Git (core.autocrlf) não sejam vistas como modificações.
function Get-Sha256([byte[]]$Bytes) {
    $ms = New-Object System.IO.MemoryStream($Bytes.Length)
    $last = $Bytes.Length - 1
    for ($i = 0; $i -le $last; $i++) {
        if ($Bytes[$i] -eq 13 -and $i -lt $last -and $Bytes[$i + 1] -eq 10) { continue }
        $ms.WriteByte($Bytes[$i])
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($ms.ToArray())) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose(); $ms.Dispose() }
}

function Get-TextFromBytes([byte[]]$Bytes) {
    $text = $Script:Utf8.GetString($Bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    return $text
}

function Read-Confirmation([string]$Message) {
    Write-Host -NoNewline "$Message "
    if ([Console]::IsInputRedirected) {
        $answer = [Console]::In.ReadLine()
        Write-Host ''
    } else {
        $answer = Read-Host
    }
    return ($null -ne $answer -and $answer.Trim() -match '^(?i)(s|sim)$')
}

function Get-Frontmatter([byte[]]$Bytes) {
    $result = @{}
    $text = Get-TextFromBytes $Bytes
    $m = [regex]::Match($text, '^---\r?\n(.*?)\r?\n---\r?\n', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $m.Success) { return $null }
    foreach ($line in ($m.Groups[1].Value -split '\r?\n')) {
        $kv = [regex]::Match($line, '^([A-Za-z][A-Za-z0-9-]*):\s*(.*)$')
        if ($kv.Success) {
            $value = $kv.Groups[2].Value.Trim()
            if ($value -match '^"(.*)"$' -or $value -match "^'(.*)'$") { $value = $Matches[1] }
            $result[$kv.Groups[1].Value] = $value
        }
    }
    return $result
}

# ---------------------------------------------------------------- caminhos

function Resolve-ProjectRoot([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { Stop-Ca 2 'Informe -Project <caminho>.' }
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $full = [System.IO.Path]::GetFullPath($full)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\', '/') }
    if (-not [System.IO.Directory]::Exists($full)) { Stop-Ca 2 "Pasta do projeto não encontrada: $full" }
    $cur = $full
    while ($cur) {
        if (([System.IO.File]::GetAttributes($cur) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Stop-Ca 1 "Link simbólico, junção ou outro ponto de reanálise não é permitido no caminho do projeto: $cur"
        }
        $cur = [System.IO.Path]::GetDirectoryName($cur)
    }
    return $full
}

function Get-RootPrefix([string]$Root) {
    if ($Root.EndsWith('\')) { return $Root }
    return $Root + '\'
}

function Assert-SafeTarget([string]$Root, [string]$Rel) {
    if ($Rel -notmatch '^(\.github|docs/projeto)(/[A-Za-z0-9][A-Za-z0-9._-]*)+$' -or $Rel -match '(^|/)\.\.?(/|$)') {
        Stop-Ca 1 "Caminho fora do permitido: $Rel"
    }
    $prefix = Get-RootPrefix $Root
    $full = [System.IO.Path]::GetFullPath($prefix + ($Rel -replace '/', '\'))
    if (-not $full.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        Stop-Ca 1 "Caminho escapa da pasta do projeto: $Rel"
    }
    if (([System.IO.File]::GetAttributes($Root) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        Stop-Ca 1 "A pasta do projeto é um ponto de reanálise: $Root"
    }
    $cur = $Root
    foreach ($part in $Rel.Split('/')) {
        $cur = [System.IO.Path]::Combine($cur, $part)
        if ([System.IO.File]::Exists($cur) -or [System.IO.Directory]::Exists($cur)) {
            if (([System.IO.File]::GetAttributes($cur) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                Stop-Ca 1 "Link simbólico, junção ou outro ponto de reanálise não é permitido: $cur"
            }
        }
    }
    if ([System.IO.Directory]::Exists($full)) { Stop-Ca 1 "Era esperado um arquivo, mas existe uma pasta: $full" }
    return $full
}

function Get-TargetHash([string]$Root, [string]$Rel) {
    $full = Assert-SafeTarget $Root $Rel
    if (-not [System.IO.File]::Exists($full)) { return $null }
    return Get-Sha256 ([System.IO.File]::ReadAllBytes($full))
}

function New-SafeDirectory([string]$Root, [string]$RelDir) {
    $cur = $Root
    $rel = ''
    foreach ($part in $RelDir.Split('/')) {
        $rel = if ($rel) { "$rel/$part" } else { $part }
        $cur = [System.IO.Path]::Combine($cur, $part)
        if (-not [System.IO.Directory]::Exists($cur)) {
            if ([System.IO.File]::Exists($cur)) { Stop-Ca 1 "Era esperada uma pasta, mas existe um arquivo: $cur" }
            [void][System.IO.Directory]::CreateDirectory($cur)
        }
        if (([System.IO.File]::GetAttributes($cur) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Stop-Ca 1 "Link simbólico, junção ou outro ponto de reanálise não é permitido: $cur"
        }
    }
}

# Publica um arquivo de forma atômica. $ExpectedHash = $null exige que o destino não exista.
# Retorna $null em caso de sucesso ou o motivo da recusa.
function Publish-File([string]$Root, [string]$Rel, [byte[]]$Bytes, [string]$ExpectedHash) {
    [void](Assert-SafeTarget $Root $Rel)
    $relDir = $Rel.Substring(0, $Rel.LastIndexOf('/'))
    New-SafeDirectory $Root $relDir
    $full = Assert-SafeTarget $Root $Rel
    $dir = [System.IO.Path]::GetDirectoryName($full)
    $tmp = [System.IO.Path]::Combine($dir, '.copilot-agents-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $fs = New-Object System.IO.FileStream($tmp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try { $fs.Write($Bytes, 0, $Bytes.Length); $fs.Flush($true) } finally { $fs.Dispose() }
        if ([string]::IsNullOrEmpty($ExpectedHash)) {
            try { [System.IO.File]::Move($tmp, $full) }
            catch { return 'o arquivo surgiu depois da validação e foi preservado' }
        } else {
            $current = $null
            if ([System.IO.File]::Exists($full)) { $current = Get-Sha256 ([System.IO.File]::ReadAllBytes($full)) }
            if ($current -ne $ExpectedHash) { return 'o arquivo mudou depois da validação e foi preservado' }
            [System.IO.File]::Replace($tmp, $full, [NullString]::Value)
        }
        return $null
    } finally {
        if ([System.IO.File]::Exists($tmp)) { [System.IO.File]::Delete($tmp) }
    }
}

# ---------------------------------------------------------------- git

function Invoke-Git([string[]]$GitArgs) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $quoted = foreach ($a in $GitArgs) { if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a } }
    $psi.Arguments = ($quoted -join ' ')
    $psi.WorkingDirectory = $Script:CatalogRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    try { $p = [System.Diagnostics.Process]::Start($psi) }
    catch { Stop-Ca 1 'Git não encontrado. Instale o Git para usar este comando.' }
    $errTask = $p.StandardError.ReadToEndAsync()
    $ms = New-Object System.IO.MemoryStream
    $p.StandardOutput.BaseStream.CopyTo($ms)
    $p.WaitForExit()
    $bytes = $ms.ToArray()
    return [pscustomobject]@{
        Code  = $p.ExitCode
        Bytes = $bytes
        Text  = $Script:Utf8.GetString($bytes).Trim()
        Error = $errTask.Result.Trim()
    }
}

function Test-CatalogGitRepo {
    $r = Invoke-Git @('rev-parse', '--show-toplevel')
    if ($r.Code -ne 0) { return $false }
    $top = [System.IO.Path]::GetFullPath(($r.Text -replace '/', '\')).TrimEnd('\')
    $me = [System.IO.Path]::GetFullPath($Script:CatalogRoot).TrimEnd('\')
    return ($top -ieq $me)
}

function Get-LocalRevision {
    try {
        if (-not (Test-CatalogGitRepo)) { return 'desconhecida' }
        $head = Invoke-Git @('rev-parse', '--verify', 'HEAD^{commit}')
        if ($head.Code -ne 0 -or $head.Text -notmatch '^[0-9a-f]{40}$') { return 'desconhecida' }
        $dirty = Invoke-Git @('status', '--porcelain', '--', 'templates', 'VERSION')
        if ($dirty.Code -eq 0 -and $dirty.Text) { return $head.Text + '+local' }
        return $head.Text
    } catch { return 'desconhecida' }
}

# ---------------------------------------------------------------- catálogo

function New-Catalog {
    return [pscustomobject]@{
        Version   = $null
        Revision  = $null
        Agents    = New-Object System.Collections.Specialized.OrderedDictionary
        Prompts   = New-Object System.Collections.Specialized.OrderedDictionary
        Memoria   = New-Object System.Collections.Specialized.OrderedDictionary
        Documentacao = New-Object System.Collections.Specialized.OrderedDictionary
        Changelog = $null
    }
}

function Add-CatalogEntry($Catalog, [string]$Path, [byte[]]$Bytes) {
    $d = [regex]::Match($Path, '^templates/documentacao/((?:[a-z0-9]+(?:-[a-z0-9]+)*/)?(?:README|[a-z0-9]+(?:-[a-z0-9]+)*))\.md$')
    if ($d.Success) { $Catalog.Documentacao[$d.Groups[1].Value] = $Bytes; return }
    $m = [regex]::Match($Path, '^templates/(agents|prompts|memoria)/([^/]+?)(\.agent\.md|\.prompt\.md|\.md)$')
    if (-not $m.Success) { return }
    $kind = $m.Groups[1].Value; $name = $m.Groups[2].Value; $ext = $m.Groups[3].Value
    if ($kind -eq 'agents' -and $ext -eq '.agent.md' -and $name -cmatch $Script:NamePattern) { $Catalog.Agents[$name] = $Bytes }
    elseif ($kind -eq 'prompts' -and $ext -eq '.prompt.md' -and $name -cmatch $Script:NamePattern) { $Catalog.Prompts[$name] = $Bytes }
    elseif ($kind -eq 'memoria' -and $ext -eq '.md' -and $name -cmatch '^(README|[a-z0-9]+(-[a-z0-9]+)*)$') { $Catalog.Memoria[$name] = $Bytes }
}

function Assert-Catalog($Catalog) {
    if ($Catalog.Version -notmatch '^\d+\.\d+\.\d+$') { Stop-Ca 1 "Versão inválida no catálogo: '$($Catalog.Version)'" }
    if ($Catalog.Agents.Count -eq 0 -or $Catalog.Prompts.Count -eq 0) { Stop-Ca 1 'Catálogo incompleto: perfis ou prompts não encontrados.' }
}

function Get-CatalogFromDisk {
    $c = New-Catalog
    $versionFile = Join-Path $Script:CatalogRoot 'VERSION'
    if (-not (Test-Path -LiteralPath $versionFile)) { Stop-Ca 1 "Arquivo VERSION não encontrado em $($Script:CatalogRoot)" }
    $c.Version = (Get-TextFromBytes ([System.IO.File]::ReadAllBytes($versionFile))).Trim()
    foreach ($sub in 'agents', 'prompts', 'memoria') {
        $dir = Join-Path $Script:CatalogRoot "templates\$sub"
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($f in (Get-ChildItem -LiteralPath $dir -File | Sort-Object Name)) {
            Add-CatalogEntry $c "templates/$sub/$($f.Name)" ([System.IO.File]::ReadAllBytes($f.FullName))
        }
    }
    $docDir = Join-Path $Script:CatalogRoot 'templates\documentacao'
    if (Test-Path -LiteralPath $docDir) {
        $prefix = $Script:CatalogRoot.TrimEnd('\') + '\'
        foreach ($f in (Get-ChildItem -LiteralPath $docDir -File -Recurse | Sort-Object FullName)) {
            $rel = $f.FullName.Substring($prefix.Length) -replace '\\', '/'
            Add-CatalogEntry $c $rel ([System.IO.File]::ReadAllBytes($f.FullName))
        }
    }
    $c.Revision = Get-LocalRevision
    Assert-Catalog $c
    return $c
}

function Get-CatalogFromGit([string]$Rev) {
    $c = New-Catalog
    $c.Revision = $Rev
    $list = Invoke-Git @('ls-tree', '-r', '--name-only', $Rev, '--', 'templates', 'VERSION', 'CHANGELOG.md')
    if ($list.Code -ne 0) { Stop-Ca 1 "Não foi possível listar o catálogo da revisão $Rev. $($list.Error)" }
    foreach ($path in (($list.Text -split '\r?\n') | Where-Object { $_ } | Sort-Object)) {
        $blob = Invoke-Git @('cat-file', 'blob', "${Rev}:$path")
        if ($blob.Code -ne 0) { Stop-Ca 1 "Não foi possível ler $path da revisão $Rev." }
        if ($path -eq 'VERSION') { $c.Version = (Get-TextFromBytes $blob.Bytes).Trim() }
        elseif ($path -eq 'CHANGELOG.md') { $c.Changelog = Get-TextFromBytes $blob.Bytes }
        else { Add-CatalogEntry $c $path $blob.Bytes }
    }
    Assert-Catalog $c
    return $c
}

function Get-PromptAgent($Catalog, [string]$Prompt) {
    $fm = Get-Frontmatter $Catalog.Prompts[$Prompt]
    if ($fm -and $fm.ContainsKey('agent')) { return $fm['agent'] }
    return $null
}

function Resolve-AgentNames([string[]]$Names, $Catalog, [bool]$Specified) {
    $all = @($Catalog.Agents.Keys)
    if (-not $Specified) { return $all }
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($raw in $Names) {
        foreach ($part in ([string]$raw -split ',')) {
            $n = $part.Trim()
            if ($n -cnotmatch $Script:NamePattern) { Stop-Ca 2 "Nome de agente inválido: '$n'. Use um destes: $($all -join ', ')." }
            if ($all -notcontains $n) { Stop-Ca 2 "Agente desconhecido: '$n'. Use um destes: $($all -join ', ')." }
            if (-not $result.Contains($n)) { $result.Add($n) }
        }
    }
    return @($all | Where-Object { $result.Contains($_) })
}

# ---------------------------------------------------------------- arquivo de controle

function Read-Lock([string]$Root) {
    $info = [pscustomobject]@{ Status = 'ausente'; Error = $null; Hash = $null; Version = $null; Revision = $null; InstalledAt = $null; Agents = @(); Files = @{} }
    $full = Assert-SafeTarget $Root $Script:LockRel
    if (-not [System.IO.File]::Exists($full)) { return $info }
    $bytes = [System.IO.File]::ReadAllBytes($full)
    $info.Hash = Get-Sha256 $bytes
    $info.Status = 'invalido'
    try { $obj = (Get-TextFromBytes $bytes) | ConvertFrom-Json }
    catch { $info.Error = 'JSON inválido'; return $info }
    if ($null -eq $obj -or $obj -isnot [System.Management.Automation.PSCustomObject]) { $info.Error = 'estrutura inválida'; return $info }
    $p = $obj.PSObject.Properties
    foreach ($k in 'schema', 'version', 'revision', 'installedAt', 'agents', 'files') {
        if ($null -eq $p[$k]) { $info.Error = "campo ausente: $k"; return $info }
    }
    if ($obj.schema -isnot [int] -or $obj.schema -ne 1) { $info.Error = 'esquema não suportado'; return $info }
    if ($obj.version -isnot [string] -or $obj.version -notmatch '^\d+\.\d+\.\d+$') { $info.Error = 'versão inválida'; return $info }
    if ($obj.revision -isnot [string] -or $obj.revision -cnotmatch '^([0-9a-f]{40}(\+local)?|desconhecida)$') { $info.Error = 'revisão inválida'; return $info }
    $parsed = [DateTimeOffset]::MinValue
    if ($obj.installedAt -isnot [string] -or -not [DateTimeOffset]::TryParse($obj.installedAt, [ref]$parsed)) { $info.Error = 'data de instalação inválida'; return $info }
    $agents = @($obj.agents)
    foreach ($a in $agents) { if ($a -isnot [string] -or $a -cnotmatch $Script:NamePattern) { $info.Error = 'nome de agente inválido'; return $info } }
    if ($obj.files -isnot [System.Management.Automation.PSCustomObject]) { $info.Error = 'lista de arquivos inválida'; return $info }
    $files = @{}
    foreach ($fp in $obj.files.PSObject.Properties) {
        if ($fp.Name -cnotmatch $Script:ManagedPattern) { $info.Error = "caminho não permitido: $($fp.Name)"; return $info }
        if ($fp.Value -isnot [string] -or $fp.Value -cnotmatch '^[0-9a-f]{64}$') { $info.Error = "hash inválido: $($fp.Name)"; return $info }
        $files[$fp.Name] = $fp.Value
    }
    $info.Status = 'valido'
    $info.Version = $obj.version
    $info.Revision = $obj.revision
    $info.InstalledAt = $obj.installedAt
    $info.Agents = $agents
    $info.Files = $files
    return $info
}

function ConvertTo-JsonString([string]$s) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $s.ToCharArray()) {
        switch ($ch) {
            '"' { [void]$sb.Append('\"') }
            '\' { [void]$sb.Append('\\') }
            default {
                if ([int]$ch -lt 0x20) { [void]$sb.Append(('\u{0:x4}' -f [int]$ch)) } else { [void]$sb.Append($ch) }
            }
        }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Write-Lock([string]$Root, $Lock, [string]$Version, [string]$Revision, [string[]]$Agents, [hashtable]$Files) {
    $agentsSorted = @($Agents | Sort-Object -Unique)
    $keys = @($Files.Keys | Sort-Object)
    if ($Lock.Status -eq 'valido' -and $Lock.Version -eq $Version -and $Lock.Revision -eq $Revision) {
        $same = (($Lock.Agents | Sort-Object -Unique) -join ',') -eq ($agentsSorted -join ',') -and $Lock.Files.Count -eq $Files.Count
        if ($same) { foreach ($k in $keys) { if ($Lock.Files[$k] -ne $Files[$k]) { $same = $false; break } } }
        if ($same) { return $null }
    }
    $nl = "`n"
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('{')
    $lines.Add('  "schema": 1,')
    $lines.Add('  "version": ' + (ConvertTo-JsonString $Version) + ',')
    $lines.Add('  "revision": ' + (ConvertTo-JsonString $Revision) + ',')
    $lines.Add('  "installedAt": ' + (ConvertTo-JsonString ([DateTimeOffset]::Now.ToString('yyyy-MM-ddTHH:mm:sszzz'))) + ',')
    $lines.Add('  "agents": [' + (($agentsSorted | ForEach-Object { ConvertTo-JsonString $_ }) -join ', ') + '],')
    if ($keys.Count -eq 0) {
        $lines.Add('  "files": {}')
    } else {
        $lines.Add('  "files": {')
        for ($i = 0; $i -lt $keys.Count; $i++) {
            $sep = if ($i -lt $keys.Count - 1) { ',' } else { '' }
            $lines.Add('    ' + (ConvertTo-JsonString $keys[$i]) + ': ' + (ConvertTo-JsonString $Files[$keys[$i]]) + $sep)
        }
        $lines.Add('  }')
    }
    $lines.Add('}')
    $bytes = $Script:Utf8.GetBytes(($lines -join $nl) + $nl)
    return Publish-File $Root $Script:LockRel $bytes (Get-TargetHash $Root $Script:LockRel)
}

# ---------------------------------------------------------------- plano e aplicação

function Get-Plan([string]$Root, $Lock, $Catalog, [string[]]$AgentSet) {
    $items = New-Object System.Collections.Generic.List[object]
    $targets = New-Object System.Collections.Generic.List[object]
    foreach ($a in $Catalog.Agents.Keys) {
        if ($AgentSet -contains $a) { $targets.Add(@('perfil', ".github/agents/$a.agent.md", $Catalog.Agents[$a])) }
    }
    foreach ($p in $Catalog.Prompts.Keys) { $targets.Add(@('prompt', ".github/prompts/$p.prompt.md", $Catalog.Prompts[$p])) }
    foreach ($t in $targets) {
        $rel = $t[1]
        $new = Get-Sha256 $t[2]
        $cur = Get-TargetHash $Root $rel
        $lockHash = $null
        if ($Lock.Status -eq 'valido' -and $Lock.Files.ContainsKey($rel)) { $lockHash = $Lock.Files[$rel] }
        if ($null -eq $cur) { $action = 'criar' }
        elseif ($cur -eq $new) { $action = 'igual' }
        elseif ($lockHash -and $cur -eq $lockHash) { $action = 'atualizar' }
        elseif ($lockHash) { $action = 'modificado' }
        else { $action = 'nao-gerenciado' }
        $items.Add([pscustomobject]@{ Kind = $t[0]; Rel = $rel; Bytes = $t[2]; New = $new; Current = $cur; LockHash = $lockHash; Action = $action })
    }
    foreach ($m in $Catalog.Memoria.Keys) {
        $rel = "$($Script:MemRel)/$m.md"
        $new = Get-Sha256 $Catalog.Memoria[$m]
        $cur = Get-TargetHash $Root $rel
        $action = if ($null -eq $cur) { 'criar-memoria' } else { 'preservar-memoria' }
        $items.Add([pscustomobject]@{ Kind = 'memoria'; Rel = $rel; Bytes = $Catalog.Memoria[$m]; New = $new; Current = $cur; LockHash = $null; Action = $action })
    }
    # A documentação do projeto só é criada quando o Documentador está (ou será) instalado,
    # e, como a memória, nunca é sobrescrita.
    $known = @($AgentSet)
    if ($Lock.Status -eq 'valido') { $known += @($Lock.Agents) }
    if ($known -contains $Script:DocAgent -and $Catalog.Agents.Contains($Script:DocAgent)) {
        foreach ($d in $Catalog.Documentacao.Keys) {
            $rel = "$($Script:DocRel)/$d.md"
            $new = Get-Sha256 $Catalog.Documentacao[$d]
            $cur = Get-TargetHash $Root $rel
            $action = if ($null -eq $cur) { 'criar-memoria' } else { 'preservar-memoria' }
            $items.Add([pscustomobject]@{ Kind = 'documentacao'; Rel = $rel; Bytes = $Catalog.Documentacao[$d]; New = $new; Current = $cur; LockHash = $null; Action = $action })
        }
    }
    return , $items
}

function Get-ActionLabel([string]$Action, [string]$Kind = '') {
    $what = if ($Kind -eq 'documentacao') { 'documentação' } else { 'memória' }
    switch ($Action) {
        'criar' { 'criar' }
        'igual' { 'sem mudança' }
        'atualizar' { 'atualizar' }
        'modificado' { 'conflito: modificado localmente' }
        'nao-gerenciado' { 'conflito: arquivo existente não gerenciado' }
        'criar-memoria' { "criar ($what)" }
        'preservar-memoria' { "preservar ($what existente)" }
        default { $Action }
    }
}

function Invoke-Publish([string]$Root, [string]$Rel, [byte[]]$Bytes, [string]$ExpectedHash) {
    try { return Publish-File $Root $Rel $Bytes $ExpectedHash }
    catch { return "falha na gravação: $($_.Exception.Message)" }
}

# $Approved: hashtable caminho -> hash atual autorizado para substituição.
function Invoke-Plan([string]$Root, $Lock, $Catalog, $Plan, [string[]]$AgentSet, [hashtable]$Approved, [string]$Revision, [bool]$AllowUnmanaged) {
    $files = @{}
    if ($Lock.Status -eq 'valido') { foreach ($k in $Lock.Files.Keys) { $files[$k] = $Lock.Files[$k] } }
    $problems = New-Object System.Collections.Generic.List[string]
    $applied = 0
    foreach ($item in $Plan) {
        $reason = $null
        switch ($item.Action) {
            'igual' { $files[$item.Rel] = $item.New }
            'criar' {
                $reason = Invoke-Publish $Root $item.Rel $item.Bytes $null
                if (-not $reason) { $files[$item.Rel] = $item.New; $applied++; Write-Info "  criado: $($item.Rel)" }
            }
            'atualizar' {
                $reason = Invoke-Publish $Root $item.Rel $item.Bytes $item.Current
                if (-not $reason) { $files[$item.Rel] = $item.New; $applied++; Write-Info "  atualizado: $($item.Rel)" }
            }
            { $_ -eq 'modificado' -or $_ -eq 'nao-gerenciado' } {
                $ok = $Approved.ContainsKey($item.Rel) -and $Approved[$item.Rel] -eq $item.Current
                if ($ok -and $item.Action -eq 'nao-gerenciado' -and -not $AllowUnmanaged) { $ok = $false }
                if ($ok) {
                    $reason = Invoke-Publish $Root $item.Rel $item.Bytes $item.Current
                    if (-not $reason) { $files[$item.Rel] = $item.New; $applied++; Write-Info "  substituído: $($item.Rel)" }
                } else {
                    $reason = 'conflito preservado'
                }
            }
            'criar-memoria' {
                $reason = Invoke-Publish $Root $item.Rel $item.Bytes $null
                if (-not $reason) { $applied++; Write-Info "  criado: $($item.Rel)" }
            }
        }
        if ($reason) { $problems.Add("$($item.Rel): $reason") }
    }
    $agents = @($AgentSet)
    if ($Lock.Status -eq 'valido') { $agents = @($Lock.Agents) + $agents }
    $lockReason = Write-Lock $Root $Lock $Catalog.Version $Revision $agents $files
    if ($lockReason) { $problems.Add("$($Script:LockRel): $lockReason") }
    return [pscustomobject]@{ Applied = $applied; Problems = $problems; Agents = @($agents | Sort-Object -Unique) }
}

function Write-PromptGuidance($Catalog, [string[]]$InstalledAgents, [string]$Root) {
    foreach ($p in $Catalog.Prompts.Keys) {
        $req = Get-PromptAgent $Catalog $p
        if ($req -and $InstalledAgents -notcontains $req) {
            Write-Info "Aviso: o comando /$p usa o agente '$req', que não está instalado. Instale-o antes de usar o comando:"
            Write-Info "  .\copilot-agents.ps1 install -Project `"$Root`" -Agent $req"
        }
    }
}

function Write-Problems($Problems) {
    if ($Problems.Count -gt 0) {
        Write-Info ''
        Write-Info 'Itens não aplicados:'
        foreach ($p in $Problems) { Write-Info "  - $p" }
    }
}

# ---------------------------------------------------------------- comandos

function Invoke-List {
    $c = Get-CatalogFromDisk
    Write-Info "Catálogo copilot-agents $($c.Version) (revisão $($c.Revision))"
    Write-Info ''
    Write-Info 'Perfis (.github/agents):'
    foreach ($a in $c.Agents.Keys) {
        $fm = Get-Frontmatter $c.Agents[$a]
        $d = if ($fm -and $fm.ContainsKey('description')) { $fm['description'] } else { '' }
        Write-Info ("  {0,-13} {1}" -f $a, $d)
    }
    Write-Info ''
    Write-Info 'Comandos de chat (.github/prompts):'
    foreach ($p in $c.Prompts.Keys) {
        Write-Info ("  /{0,-17} agente: {1}" -f $p, (Get-PromptAgent $c $p))
    }
    Write-Info ''
    Write-Info "Memória ($($Script:MemRel)):"
    foreach ($m in $c.Memoria.Keys) { Write-Info "  $m.md" }
    Write-Info ''
    Write-Info "Documentação do projeto ($($Script:DocRel), criada com o perfil $($Script:DocAgent)):"
    foreach ($d in $c.Documentacao.Keys) { Write-Info "  $d.md" }
    return 0
}

function Invoke-Install {
    $root = Resolve-ProjectRoot $Project
    $catalog = Get-CatalogFromDisk
    $agentSet = Resolve-AgentNames $Agent $catalog ($PSBoundParameters_Outer.ContainsKey('Agent'))
    $lock = Read-Lock $root
    if ($lock.Status -eq 'invalido') {
        Write-Info "Aviso: o arquivo de controle $($Script:LockRel) é inválido ($($lock.Error)) e será ignorado. Arquivos existentes diferentes do catálogo serão tratados como conflito."
    }
    Write-Info "Instalando copilot-agents $($catalog.Version) em $root"
    Write-Info "Perfis: $($agentSet -join ', ')"
    $plan = Get-Plan $root $lock $catalog $agentSet
    $conflicts = @($plan | Where-Object { $_.Action -eq 'modificado' -or $_.Action -eq 'nao-gerenciado' })
    $approved = @{}
    if ($conflicts.Count -gt 0) {
        Write-Info ''
        Write-Info 'Conflitos encontrados:'
        foreach ($c in $conflicts) { Write-Info "  - $($c.Rel) ($(Get-ActionLabel $c.Action))" }
        if ($Force) {
            if (Read-Confirmation "Substituir $($conflicts.Count) arquivo(s) em conflito pelo conteúdo do catálogo? [s/N]") {
                foreach ($c in $conflicts) { $approved[$c.Rel] = $c.Current }
            } else {
                Write-Info 'Substituição recusada; os conflitos serão preservados.'
            }
        } else {
            Write-Info 'Os conflitos serão preservados. Para substituí-los, use -Force e confirme.'
        }
    }
    Write-Info ''
    $result = Invoke-Plan $root $lock $catalog $plan $agentSet $approved $catalog.Revision $true
    Write-Problems $result.Problems
    Write-PromptGuidance $catalog $result.Agents $root
    Write-Info ''
    if ($result.Problems.Count -gt 0) { Write-Info 'Instalação concluída com itens preservados.'; return 3 }
    Write-Info 'Instalação concluída.'
    return 0
}

function Invoke-Status {
    $root = Resolve-ProjectRoot $Project
    $lock = Read-Lock $root
    if ($lock.Status -eq 'ausente') { Write-Info "O catálogo não está instalado em $root."; return 1 }
    if ($lock.Status -eq 'invalido') { Write-Info "Arquivo de controle inválido: $($lock.Error). Reinstale com 'install'."; return 1 }
    Write-Info "Projeto: $root"
    Write-Info "Versão instalada: $($lock.Version)"
    Write-Info "Revisão de origem: $($lock.Revision)"
    Write-Info "Instalado em: $($lock.InstalledAt)"
    Write-Info "Perfis: $(($lock.Agents | Sort-Object) -join ', ')"
    Write-Info ''
    Write-Info 'Arquivos gerenciados:'
    $pending = 0
    foreach ($rel in ($lock.Files.Keys | Sort-Object)) {
        $cur = Get-TargetHash $root $rel
        if ($null -eq $cur) { $s = 'ausente'; $pending++ }
        elseif ($cur -eq $lock.Files[$rel]) { $s = 'ok' }
        else { $s = 'modificado'; $pending++ }
        Write-Info ("  {0,-11} {1}" -f $s, $rel)
    }
    Write-Info ''
    Write-Info 'Memória:'
    $catalog = Get-CatalogFromDisk
    foreach ($m in $catalog.Memoria.Keys) {
        $rel = "$($Script:MemRel)/$m.md"
        $cur = Get-TargetHash $root $rel
        if ($null -eq $cur) { $s = 'ausente'; $pending++ }
        elseif ($cur -eq (Get-Sha256 $catalog.Memoria[$m])) { $s = 'modelo' }
        else { $s = 'preenchida' }
        Write-Info ("  {0,-11} {1}" -f $s, $rel)
    }
    if ($lock.Agents -contains $Script:DocAgent) {
        Write-Info ''
        Write-Info "Documentação ($($Script:DocRel)):"
        foreach ($d in $catalog.Documentacao.Keys) {
            $rel = "$($Script:DocRel)/$d.md"
            $cur = Get-TargetHash $root $rel
            if ($null -eq $cur) { $s = 'ausente'; $pending++ }
            elseif ($cur -eq (Get-Sha256 $catalog.Documentacao[$d])) { $s = 'modelo' }
            else { $s = 'preenchida' }
            Write-Info ("  {0,-11} {1}" -f $s, $rel)
        }
    }
    if ($pending -gt 0) { Write-Info ''; Write-Info "$pending item(ns) ausente(s) ou modificado(s). Ausências podem ser restauradas com 'install'." }
    return 0
}

function Get-ChangelogNotes([string]$Changelog, [string]$FromVersion) {
    $notes = New-Object System.Collections.Generic.List[string]
    if (-not $Changelog) { return , $notes }
    $from = [version]$FromVersion
    $include = $false
    foreach ($line in ($Changelog -split '\r?\n')) {
        $m = [regex]::Match($line, '^## \[(\d+\.\d+\.\d+)\]')
        if ($m.Success) { $include = ([version]$m.Groups[1].Value -gt $from) }
        elseif ($line -match '^## ') { $include = $false }
        if ($include) { $notes.Add($line) }
    }
    return , $notes
}

function Invoke-Update {
    $root = Resolve-ProjectRoot $Project
    $lock = Read-Lock $root
    if ($lock.Status -eq 'ausente') { Stop-Ca 1 "O catálogo não está instalado em $root. Use 'install' primeiro." }
    if ($lock.Status -eq 'invalido') { Stop-Ca 1 "Arquivo de controle inválido ($($lock.Error)); a atualização não pode confiar nele. Reinstale com 'install'." }
    if (-not (Test-CatalogGitRepo)) { Stop-Ca 1 "A pasta do catálogo não é um clone Git: $($Script:CatalogRoot)" }
    $fetch = Invoke-Git @('fetch', '--quiet', 'origin', 'main')
    if ($fetch.Code -ne 0) { Stop-Ca 1 "Falha ao buscar origin/main: $($fetch.Error)" }
    $remote = Invoke-Git @('rev-parse', '--verify', 'refs/remotes/origin/main^{commit}')
    if ($remote.Code -ne 0 -or $remote.Text -notmatch '^[0-9a-f]{40}$') { Stop-Ca 1 'Não foi possível resolver origin/main.' }
    $remoteRev = $remote.Text
    $head = Invoke-Git @('rev-parse', '--verify', 'HEAD^{commit}')
    if ($head.Code -ne 0) { Stop-Ca 1 'Não foi possível resolver HEAD do catálogo.' }
    $headRev = $head.Text

    $catalog = Get-CatalogFromGit $remoteRev
    $agentSet = @($lock.Agents | Where-Object { $catalog.Agents.Contains($_) })
    $removed = @($lock.Agents | Where-Object { -not $catalog.Agents.Contains($_) })
    $plan = Get-Plan $root $lock $catalog $agentSet
    $changes = @($plan | Where-Object { $_.Action -eq 'criar' -or $_.Action -eq 'atualizar' -or $_.Action -eq 'criar-memoria' })
    $blockedManaged = @($plan | Where-Object { $_.Action -eq 'modificado' })
    $blockedUnmanaged = @($plan | Where-Object { $_.Action -eq 'nao-gerenciado' })
    $memNotes = @($plan | Where-Object { $_.Action -eq 'preservar-memoria' -and $_.Current -ne $_.New })
    $cloneBehind = ($headRev -ne $remoteRev)
    $versionChanged = ($lock.Version -ne $catalog.Version)
    $hasUpdate = $changes.Count -gt 0 -or $blockedManaged.Count -gt 0 -or $blockedUnmanaged.Count -gt 0 -or $cloneBehind -or $versionChanged

    Write-Info "Projeto: $root"
    Write-Info "Versão instalada: $($lock.Version) | disponível em origin/main: $($catalog.Version) (revisão $($remoteRev.Substring(0, 12)))"
    if ($cloneBehind) { Write-Info "O clone local do catálogo está em $($headRev.Substring(0, 12)) e será avançado por fast-forward." }
    if ($changes.Count -gt 0) {
        Write-Info ''
        Write-Info 'Mudanças a aplicar:'
        foreach ($c in $changes) { Write-Info "  - $(Get-ActionLabel $c.Action $c.Kind): $($c.Rel)" }
    }
    if ($blockedManaged.Count -gt 0) {
        Write-Info ''
        Write-Info 'Bloqueados (modificados localmente; exigem -Force e confirmação separada):'
        foreach ($c in $blockedManaged) { Write-Info "  - $($c.Rel)" }
    }
    if ($blockedUnmanaged.Count -gt 0) {
        Write-Info ''
        Write-Info "Bloqueados (arquivos existentes não gerenciados; o update não os adota, use 'install -Force'):"
        foreach ($c in $blockedUnmanaged) { Write-Info "  - $($c.Rel)" }
    }
    if ($memNotes.Count -gt 0) {
        Write-Info ''
        Write-Info 'Modelos de memória ou documentação diferentes do conteúdo existente (o conteúdo existente não será alterado):'
        foreach ($c in $memNotes) { Write-Info "  - $($c.Rel)" }
    }
    $notInstalled = @($catalog.Agents.Keys | Where-Object { $lock.Agents -notcontains $_ })
    if ($notInstalled.Count -gt 0) {
        Write-Info ''
        Write-Info "Perfis do catálogo não instalados neste projeto (o update não os adiciona): $($notInstalled -join ', ')"
        Write-Info "  Para instalar: .\copilot-agents.ps1 install -Project `"$root`" -Agent $($notInstalled -join ',')"
    }
    if ($removed.Count -gt 0) {
        Write-Info ''
        Write-Info "Perfis instalados que não existem mais no catálogo (mantidos sem alteração): $($removed -join ', ')"
    }
    if ($versionChanged) {
        $notes = Get-ChangelogNotes $catalog.Changelog $lock.Version
        if ($notes.Count -gt 0) {
            Write-Info ''
            Write-Info 'Notas do CHANGELOG:'
            foreach ($n in $notes) { Write-Info "  $n" }
        }
    }
    Write-Info ''
    if (-not $hasUpdate) { Write-Info 'O projeto está atualizado.'; return 0 }
    if ($Check) { Write-Info 'Há atualização disponível.'; return 10 }

    if (-not $Yes) {
        if (-not (Read-Confirmation 'Deseja atualizar? [s/N]')) { Write-Info 'Atualização cancelada. Nada foi alterado.'; return 4 }
    }
    $approved = New-Object System.Collections.Generic.List[string]
    if ($blockedManaged.Count -gt 0) {
        if ($Force) {
            if (Read-Confirmation "Substituir $($blockedManaged.Count) arquivo(s) modificado(s) localmente? Esta confirmação não é dispensada por -Yes. [s/N]") {
                foreach ($c in $blockedManaged) { $approved.Add("$($c.Rel)=$($c.Current)") }
            } else {
                Write-Info 'Substituição recusada; os arquivos modificados serão preservados.'
            }
        } else {
            Write-Info 'Os arquivos modificados serão preservados. Para substituí-los, use -Force e confirme.'
        }
    }

    if ($cloneBehind) {
        $branch = Invoke-Git @('symbolic-ref', '--quiet', '--short', 'HEAD')
        if ($branch.Code -ne 0 -or $branch.Text -ne 'main') { Stop-Ca 1 "O clone do catálogo precisa estar no branch main (atual: '$($branch.Text)'). Nada foi alterado." }
        $dirty = Invoke-Git @('status', '--porcelain')
        if ($dirty.Code -ne 0 -or $dirty.Text) { Stop-Ca 1 'O clone do catálogo tem alterações locais. Nada foi alterado.' }
        $ff = Invoke-Git @('merge-base', '--is-ancestor', 'HEAD', $remoteRev)
        if ($ff.Code -ne 0) { Stop-Ca 1 'O clone do catálogo não pode avançar por fast-forward até origin/main. Nada foi alterado.' }
        $pull = Invoke-Git @('pull', '--ff-only', '--quiet', 'origin', 'main')
        if ($pull.Code -ne 0) { Stop-Ca 1 "Falha no git pull --ff-only: $($pull.Error). O projeto não foi alterado." }
        $after = Invoke-Git @('rev-parse', '--verify', 'HEAD^{commit}')
        if ($after.Text -ne $remoteRev) { Stop-Ca 1 'O HEAD do catálogo não corresponde à revisão aprovada. O projeto não foi alterado.' }
    }

    $script = Join-Path $Script:CatalogRoot 'copilot-agents.ps1'
    $psExe = (Get-Process -Id $PID).Path
    $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, 'aplicar-atualizacao', '-Project', $root, '-Revisao', $remoteRev)
    if ($approved.Count -gt 0) { $childArgs += @('-Aprovados', ($approved -join ',')) }
    & $psExe @childArgs | Out-Host
    return $LASTEXITCODE
}

function Invoke-ApplyUpdate {
    if ($Revisao -cnotmatch '^[0-9a-f]{40}$') { Stop-Ca 2 'Revisão inválida.' }
    $root = Resolve-ProjectRoot $Project
    $lock = Read-Lock $root
    if ($lock.Status -ne 'valido') { Stop-Ca 1 'Arquivo de controle ausente ou inválido.' }
    $head = Invoke-Git @('rev-parse', '--verify', 'HEAD^{commit}')
    if ($head.Code -ne 0 -or $head.Text -ne $Revisao) { Stop-Ca 1 'O HEAD do catálogo não corresponde à revisão aprovada. O projeto não foi alterado.' }
    $catalog = Get-CatalogFromGit $Revisao
    $agentSet = @($lock.Agents | Where-Object { $catalog.Agents.Contains($_) })
    $approved = @{}
    if ($Aprovados) {
        foreach ($entry in ($Aprovados -split ',')) {
            $m = [regex]::Match($entry, '^(.+)=([0-9a-f]{64})$')
            if (-not $m.Success -or $m.Groups[1].Value -cnotmatch $Script:ManagedPattern) { Stop-Ca 2 "Aprovação inválida: $entry" }
            $approved[$m.Groups[1].Value] = $m.Groups[2].Value
        }
    }
    $plan = Get-Plan $root $lock $catalog $agentSet
    Write-Info 'Aplicando atualização:'
    $result = Invoke-Plan $root $lock $catalog $plan $agentSet $approved $Revisao $false
    Write-Problems $result.Problems
    Write-PromptGuidance $catalog $result.Agents $root
    Write-Info ''
    if ($result.Problems.Count -gt 0) { Write-Info "Atualização para $($catalog.Version) concluída com itens preservados."; return 3 }
    Write-Info "Atualização para $($catalog.Version) concluída."
    return 0
}

function Assert-Options([string[]]$Allowed) {
    foreach ($k in $PSBoundParameters_Outer.Keys) {
        if ($k -eq 'Command') { continue }
        if ($Allowed -notcontains $k) { Stop-Ca 2 "A opção -$k não é válida para o comando '$Command'." }
    }
}

function Write-Usage {
    Write-Info 'Uso:'
    Write-Info '  .\copilot-agents.ps1 list'
    Write-Info '  .\copilot-agents.ps1 install -Project <caminho> [-Agent <nomes>] [-Force]'
    Write-Info '  .\copilot-agents.ps1 status  -Project <caminho>'
    Write-Info '  .\copilot-agents.ps1 update  -Project <caminho> [-Check] [-Yes] [-Force]'
}

# ---------------------------------------------------------------- entrada

$PSBoundParameters_Outer = $PSBoundParameters
$exitCode = 0
try {
    switch ($Command) {
        'list' { Assert-Options @(); $exitCode = Invoke-List }
        'install' { Assert-Options @('Project', 'Agent', 'Force'); $exitCode = Invoke-Install }
        'status' { Assert-Options @('Project'); $exitCode = Invoke-Status }
        'update' {
            Assert-Options @('Project', 'Check', 'Yes', 'Force')
            if ($Check -and ($Yes -or $Force)) { Stop-Ca 2 'A opção -Check não pode ser combinada com -Yes ou -Force.' }
            $exitCode = Invoke-Update
        }
        'aplicar-atualizacao' { Assert-Options @('Project', 'Revisao', 'Aprovados'); $exitCode = Invoke-ApplyUpdate }
        default {
            if ($Command) { [Console]::Error.WriteLine("Erro: comando desconhecido '$Command'.") }
            Write-Usage
            $exitCode = 2
        }
    }
} catch {
    $ex = $_.Exception
    $code = 1
    if ($ex.Data.Contains('caExit')) { $code = [int]$ex.Data['caExit'] }
    [Console]::Error.WriteLine("Erro: $($ex.Message)")
    $exitCode = $code
}
exit $exitCode
