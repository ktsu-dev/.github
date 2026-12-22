<#
.SYNOPSIS
	Checks that no shared workflow publishes to Winget.

.DESCRIPTION
	Winget publishing was retired rather than fixed (ktsu-dev/KtsuBuild#162): `ktsubuild winget
	generate` looked for release zips named for the repository, while releases name them for the
	executable project, so every app repository following the <Repo>.App / .ConsoleApp / .Tool
	convention published nothing and the step still passed. KtsuBuild removes the command, so a
	workflow that still calls it would fail every release once the tool updates.

	This holds .github/workflows to that: no workflow runs `ktsubuild winget`, and the manifest
	sync workflow that copied its output to the ktsu-dev/winget-pkgs fork is gone.

	Run with pwsh: ./scripts/tests/no-winget.tests.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib' 'test-support.ps1')

$script:Root = Join-Path $PSScriptRoot '..' '..' | Resolve-Path
$script:WorkflowsPath = Join-Path $script:Root '.github' 'workflows'
$script:Failures = 0
$script:Count = 0

function Test-Case {
	param([string]$Name, [scriptblock]$Assertion)

	$script:Count++
	$problem = & $Assertion
	Write-CaseResult -Name $Name -Problem $problem
}

$workflows = @(Get-ChildItem -Path $script:WorkflowsPath -File |
	Where-Object { $_.Extension -in '.yml', '.yaml' })

Test-Case -Name 'the workflows directory holds workflows' -Assertion {
	if ($workflows.Count -eq 0) {
		return "no workflows found under $script:WorkflowsPath, so the checks below would pass vacuously."
	}
}

Test-Case -Name 'no workflow runs ktsubuild winget' -Assertion {
	$offenders = @($workflows | Where-Object {
			(Get-Content -LiteralPath $_.FullName -Raw) -match 'ktsubuild\s+winget'
		} | ForEach-Object { $_.Name })

	if ($offenders.Count -gt 0) {
		return "these workflows still run 'ktsubuild winget', which KtsuBuild no longer has: $($offenders -join ', ')."
	}
}

Test-Case -Name 'no workflow syncs Winget manifests' -Assertion {
	$offenders = @($workflows | Where-Object {
			(Get-Content -LiteralPath $_.FullName -Raw) -match 'winget-manifests|winget-pkgs\.git'
		} | ForEach-Object { $_.Name })

	if ($offenders.Count -gt 0) {
		return "these workflows still produce or sync Winget manifests: $($offenders -join ', ')."
	}
}

Complete-Tests
