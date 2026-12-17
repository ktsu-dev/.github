<#
.SYNOPSIS
	Shared setup for the tests that run a workflow step's script exactly as written.

.DESCRIPTION
	Dot-source this from a *.tests.ps1 with the name of the workflow under test:

		. (Join-Path $PSScriptRoot 'lib' 'workflow-step.ps1') -WorkflowFile 'update-readme.yml'

	It loads .github/workflows/<WorkflowFile> into $script:Workflow and $script:Lines, starts the
	case counts, brings in test-support.ps1, and defines Get-StepScript, New-Origin and Test-Case.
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

. (Join-Path $PSScriptRoot 'test-support.ps1')

# The script under `run: |` of the step with the given name.
function Get-StepScript {
	param([string]$StepName)

	$lines = $script:Lines
	$named = -1
	for ($i = 0; $i -lt $lines.Count; $i++) {
		if ($lines[$i] -match "^\s*- name: $([regex]::Escape($StepName))\s*$") { $named = $i; break }
	}
	if ($named -lt 0) { throw "No step named '$StepName' in $script:Workflow." }

	$end = $named + 1
	while ($end -lt $lines.Count -and $lines[$end] -notmatch '^\s*- name:') { $end++ }
	$step = @(if ($end -gt $named + 1) { $lines[($named + 1)..($end - 1)] })
	return Get-RunBlock -Lines $step -Source "step '$StepName' of $script:Workflow"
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

# Runs the calling file's Invoke-CommitStep with $Meanwhile and checks the result with $Assertion.
function Test-Case {
	param([string]$Name, [scriptblock]$Meanwhile, [scriptblock]$Assertion)
	Assert-Case -Name $Name -Result (Invoke-CommitStep -Meanwhile $Meanwhile) -Assertion $Assertion
}
