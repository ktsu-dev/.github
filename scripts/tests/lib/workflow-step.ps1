<#
.SYNOPSIS
	Shared setup for the tests that run a workflow step's script exactly as written.

.DESCRIPTION
	Dot-source this from a *.tests.ps1 with the name of the workflow under test:

		. (Join-Path $PSScriptRoot 'lib' 'workflow-step.ps1') -WorkflowFile 'update-readme.yml'

	It loads .github/workflows/<WorkflowFile> into $script:Workflow and $script:Lines, starts the
	case counts, and defines Get-StepScript, Invoke-Git, Write-File, New-Origin, Test-Case and
	Complete-Tests.
	The calling file defines Invoke-CommitStep, which Test-Case runs once for each case.

	The name does not end in .tests.ps1, so script-tests.yml does not run this file on its own.
#>
[CmdletBinding()]
param(
	[Parameter(Mandatory)]
	[string]$WorkflowFile
)

$script:Workflow = Join-Path $PSScriptRoot '..' '..' '..' '.github' 'workflows' $WorkflowFile | Resolve-Path
$script:Lines = Get-Content -LiteralPath $script:Workflow
$script:Failures = 0
$script:Count = 0

# The block scalar under `run: |` of the step with the given name.
function Get-StepScript {
	param([string]$StepName)

	$lines = $script:Lines
	$named = -1
	for ($i = 0; $i -lt $lines.Count; $i++) {
		if ($lines[$i] -match "^\s*- name: $([regex]::Escape($StepName))\s*$") { $named = $i; break }
	}
	if ($named -lt 0) { throw "No step named '$StepName' in $script:Workflow." }

	$start = -1
	for ($i = $named + 1; $i -lt $lines.Count; $i++) {
		if ($lines[$i] -match '^\s*- name:') { break }
		if ($lines[$i] -match '^(\s*)run: \|\s*$') { $start = $i + 1; $indent = $Matches[1].Length; break }
	}
	if ($start -lt 0) { throw "Step '$StepName' has no 'run: |' block." }

	$body = @()
	for ($i = $start; $i -lt $lines.Count; $i++) {
		$line = $lines[$i]
		if ($line.Trim() -and ($line.Length - $line.TrimStart().Length) -le $indent) { break }
		$body += if ($line.Length -gt $indent + 2) { $line.Substring($indent + 2) } else { $line.Trim() }
	}
	return ($body -join "`n") + "`n"
}

function Invoke-Git {
	param([string]$Dir, [Parameter(ValueFromRemainingArguments)][string[]]$GitArgs)
	$out = & git -C $Dir @GitArgs 2>&1 | Out-String
	if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') failed in ${Dir}:`n$out" }
	return $out.Trim()
}

function Write-File {
	param([string]$Path, [string]$Text)
	New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
	Set-Content -LiteralPath $Path -Value $Text -NoNewline
}

# Creates a bare repository at $Origin whose main holds $Files (relative path to content), pushed
# from a seed clone at $Seed.
function New-Origin {
	param([string]$Origin, [string]$Seed, [System.Collections.IDictionary]$Files)

	& git init -q --bare -b main $Origin
	& git init -q -b main $Seed
	Invoke-Git $Seed config user.email 'seed@example.com' | Out-Null
	Invoke-Git $Seed config user.name 'seed' | Out-Null
	foreach ($file in $Files.GetEnumerator()) {
		Write-File (Join-Path $Seed $file.Key) $file.Value
	}
	Invoke-Git $Seed add -A | Out-Null
	Invoke-Git $Seed commit -q -m 'seed' | Out-Null
	Invoke-Git $Seed push -q $Origin main | Out-Null
}

# Runs the calling file's Invoke-CommitStep with $Meanwhile, then $Assertion on its result. The
# assertion returns nothing when the case holds, or a sentence saying what went wrong.
function Test-Case {
	param([string]$Name, [scriptblock]$Meanwhile, [scriptblock]$Assertion)

	$script:Count++
	$result = Invoke-CommitStep -Meanwhile $Meanwhile
	$problem = & $Assertion $result
	if ($problem) {
		$script:Failures++
		Write-Host "FAIL  $Name" -ForegroundColor Red
		Write-Host "      $problem" -ForegroundColor Red
		Write-Host "      exit $($result.Code); output:`n      $($result.Output.Trim() -replace "`n", "`n      ")" -ForegroundColor Red
		return
	}
	Write-Host "ok    $Name" -ForegroundColor Green
}

# Prints the summary and ends the calling script, with exit code 1 when any case failed.
function Complete-Tests {
	Write-Host ''
	if ($script:Failures -gt 0) {
		Write-Host "$script:Failures of $script:Count case(s) failed." -ForegroundColor Red
		exit 1
	}

	Write-Host "All $script:Count case(s) passed." -ForegroundColor Green
	exit 0
}
