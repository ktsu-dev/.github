<#
.SYNOPSIS
	Helpers shared by the tests under scripts/tests.

.DESCRIPTION
	Dot-source this from a *.tests.ps1 that has set $script:Failures and $script:Count to 0:

		. (Join-Path $PSScriptRoot 'lib' 'test-support.ps1')

	It defines Invoke-Git, Write-File, Get-RunBlock, Write-CaseResult, Assert-Case and
	Complete-Tests. The name does
	not end in .tests.ps1, so script-tests.yml does not run this file on its own.
#>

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

# The block scalar under the first `run: |` in $Lines, without its indent. $Source says where
# the lines came from, for the error when they hold no such block.
function Get-RunBlock {
	param([string[]]$Lines, [string]$Source)

	$start = -1
	for ($i = 0; $i -lt $Lines.Count; $i++) {
		if ($Lines[$i] -match '^(\s*)run: \|\s*$') { $start = $i + 1; $indent = $Matches[1].Length; break }
	}
	if ($start -lt 0) { throw "No 'run: |' block in $Source." }

	$body = @()
	for ($i = $start; $i -lt $Lines.Count; $i++) {
		$line = $Lines[$i]
		if ($line.Trim() -and ($line.Length - $line.TrimStart().Length) -le $indent) { break }
		$body += if ($line.Length -gt $indent + 2) { $line.Substring($indent + 2) } else { $line.Trim() }
	}
	return ($body -join "`n") + "`n"
}

# Prints one case's result and counts it as failed when $Problem is set. $Detail, when given, is
# printed indented under the problem.
function Write-CaseResult {
	param([string]$Name, [string]$Problem, [string]$Detail)

	if (-not $Problem) {
		Write-Host "ok    $Name" -ForegroundColor Green
		return
	}
	$script:Failures++
	Write-Host "FAIL  $Name" -ForegroundColor Red
	Write-Host "      $Problem" -ForegroundColor Red
	if ($Detail) { Write-Host "      $($Detail.Trim() -replace "`n", "`n      ")" -ForegroundColor Red }
}

# Counts one case and runs $Assertion on $Result, which carries Code and Output. The assertion
# returns nothing when the case holds, or a sentence saying what went wrong.
function Assert-Case {
	param([string]$Name, $Result, [scriptblock]$Assertion)

	$script:Count++
	$problem = & $Assertion $Result
	Write-CaseResult -Name $Name -Problem $problem -Detail "exit $($Result.Code); output:`n$($Result.Output.Trim())"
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
