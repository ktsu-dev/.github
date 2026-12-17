<#
.SYNOPSIS
	Runs the commit step of update-sdks.yml against a branch that moved during the verification build.

.DESCRIPTION
	Update SDKs builds and tests a repository for up to twenty minutes before it pushes the new
	pins. A `[bot][skip ci] Update Metadata` commit landing in that time made the bare `git push`
	fail with "fetch first", so the job would have gone intermittently red as soon as repositories
	started calling it. See ktsu-dev/.github#64, and #55 for the same race in update-readme.yml.

	The step's PowerShell is taken from the workflow as written and run the way Actions runs a
	`shell: pwsh` step, in a full clone of a local bare repository, as actions/checkout leaves it
	with fetch-depth 0. The cases move the remote branch underneath it and check that the pins
	reach the branch on top of an unrelated commit, and that a commit touching the pinned file
	stops the push rather than overwriting it.

	Run with pwsh: ./scripts/tests/update-sdks-workflow.tests.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib' 'workflow-step.ps1') -WorkflowFile 'update-sdks.yml'

# Builds a bare `origin` holding main, a full checkout of it standing in for the runner, and a
# second clone that plays whoever pushes while the build runs. The checkout has global.json
# rewritten and unstaged, as the Update SDK versions step leaves it. $Meanwhile runs against the
# second clone before the step does.
function Invoke-CommitStep {
	param([scriptblock]$Meanwhile)

	$dir = Join-Path ([System.IO.Path]::GetTempPath()) "update-sdks-$([guid]::NewGuid())"
	New-Item -ItemType Directory -Path $dir | Out-Null
	try {
		$origin = Join-Path $dir 'origin.git'
		$seed = Join-Path $dir 'seed'
		$runner = Join-Path $dir 'runner'
		$other = Join-Path $dir 'other'

		New-Origin -Origin $origin -Seed $seed -Files ([ordered]@{
			'global.json' = "{ `"msbuild-sdks`": { `"ktsu.Sdk`": `"2.30.0`" } }`n"
			'README.md' = "old readme`n"
		})

		& git clone -q --branch main "file://$origin" $runner 2>&1 | Out-Null
		& git clone -q "file://$origin" $other 2>&1 | Out-Null
		foreach ($clone in $runner, $other) {
			Invoke-Git $clone config user.email 'bot@example.com' | Out-Null
			Invoke-Git $clone config user.name 'bot' | Out-Null
		}

		if ($Meanwhile) { & $Meanwhile $other }

		Write-File (Join-Path $runner 'global.json') "{ `"msbuild-sdks`": { `"ktsu.Sdk`": `"2.31.2`" } }`n"

		# Actions runs a `shell: pwsh` step as this file: the preference set first and the last
		# native exit code returned at the end.
		$scriptPath = Join-Path $dir 'step.ps1'
		$body = "`$ErrorActionPreference = 'stop'`n" + (Get-StepScript -StepName 'Commit and push') +
			"if ((Test-Path -LiteralPath variable:\LASTEXITCODE)) { exit `$LASTEXITCODE }`n"
		Set-Content -LiteralPath $scriptPath -Value $body -NoNewline

		$env:GITHUB_REF_NAME = 'main'
		$env:SUMMARY = '- ktsu.Sdk: 2.30.0 -> 2.31.2'
		$env:RUN_URL = 'https://example.invalid/run'
		Push-Location $runner
		try {
			$output = & pwsh -NoProfile -File $scriptPath 2>&1 | Out-String
			$code = $LASTEXITCODE
		}
		finally {
			Pop-Location
			Remove-Item Env:GITHUB_REF_NAME, Env:SUMMARY, Env:RUN_URL -ErrorAction SilentlyContinue
		}

		$globalJson = Invoke-Git $origin show main:global.json
		$readme = Invoke-Git $origin show main:README.md
		$subjects = @((Invoke-Git $origin log --format=%s main) -split "`n")
		$midRebase = (Test-Path (Join-Path $runner '.git' 'rebase-merge')) -or (Test-Path (Join-Path $runner '.git' 'rebase-apply'))
		return [pscustomobject]@{
			Code = $code; Output = $output; GlobalJson = $globalJson; Readme = $readme
			Subjects = $subjects; MidRebase = $midRebase
		}
	}
	finally {
		Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
	}
}

Test-Case -Name 'pushes the pins when the branch has not moved' -Assertion {
	param($r)
	if ($r.Code -ne 0) { return 'the step failed on an unmoved branch.' }
	if ($r.GlobalJson -notmatch '2\.31\.2') { return "main's global.json is '$($r.GlobalJson)'." }
	if ($r.Subjects[0] -ne 'Pin ktsu SDKs to one version') { return "main's tip is '$($r.Subjects[0])'." }
}

Test-Case -Name 'pushes the pins on top of a metadata commit that landed during the build' -Meanwhile {
	param($other)
	Write-File (Join-Path $other 'README.md') "new readme`n"
	Invoke-Git $other commit -q -am '[bot][skip ci] Update Metadata' | Out-Null
	Invoke-Git $other push -q origin main | Out-Null
} -Assertion {
	param($r)
	if ($r.Code -ne 0) { return 'the push was rejected because the branch moved during the build.' }
	if ($r.GlobalJson -notmatch '2\.31\.2') { return "main's global.json is '$($r.GlobalJson)', not the pinned one." }
	if ($r.Readme -ne 'new readme') { return 'the commit that landed meanwhile is no longer on main.' }
	if ($r.Subjects[0] -ne 'Pin ktsu SDKs to one version') { return "main's tip is '$($r.Subjects[0])'." }
}

Test-Case -Name 'pushes nothing when the pinned file changed on the branch during the build' -Meanwhile {
	param($other)
	Write-File (Join-Path $other 'global.json') "{ `"msbuild-sdks`": { `"ktsu.Sdk`": `"2.32.0`" } }`n"
	Invoke-Git $other commit -q -am 'Bump ktsu.Sdk' | Out-Null
	Invoke-Git $other push -q origin main | Out-Null
} -Assertion {
	param($r)
	if ($r.Code -eq 0) { return 'the step succeeded although the pins it built no longer apply.' }
	if ($r.GlobalJson -notmatch '2\.32\.0') { return "main's global.json is '$($r.GlobalJson)', so the run overwrote the newer bump." }
	if ($r.Subjects[0] -ne 'Bump ktsu.Sdk') { return "main's tip is '$($r.Subjects[0])'." }
	if ($r.MidRebase) { return 'the checkout was left in the middle of a rebase.' }
}

Complete-Tests
