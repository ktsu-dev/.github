<#
.SYNOPSIS
	Runs the commit step of update-readme.yml against a branch that moved during generation.

.DESCRIPTION
	Update Readme spends about ten minutes generating the profile README before it commits.
	Anything that lands on main in that time made the bare `git push` fail with "fetch first",
	so every burst of merges turned the workflow red. See ktsu-dev/.github#55.

	The step's bash is taken from the workflow as written and run, under `bash -e` as Actions
	runs it, in a shallow clone of a local bare repository, the way actions/checkout leaves the
	runner. The cases move the remote branch underneath it and check that the generated README
	still reaches the branch, on top of what landed meanwhile.

	The concurrency group is also checked for cancel-in-progress, so a newer run replaces one
	that is still generating instead of queueing behind it.

	Run with pwsh: ./scripts/tests/update-readme-workflow.tests.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib' 'workflow-step.ps1') -WorkflowFile 'update-readme.yml'

# Builds a bare `origin` holding main, a shallow checkout of it standing in for the runner,
# and a second clone that plays whoever merges while the README is generated. The checkout
# has the newly generated README staged, as the Check for Changes step leaves it. $Meanwhile
# runs against the second clone before the step does.
function Invoke-CommitStep {
	param([scriptblock]$Meanwhile)

	$dir = Join-Path ([System.IO.Path]::GetTempPath()) "update-readme-$([guid]::NewGuid())"
	New-Item -ItemType Directory -Path $dir | Out-Null
	try {
		$origin = Join-Path $dir 'origin.git'
		$seed = Join-Path $dir 'seed'
		$runner = Join-Path $dir 'runner'
		$other = Join-Path $dir 'other'

		New-Origin -Origin $origin -Seed $seed -Files ([ordered]@{
			'profile/README.md' = "old readme`n"
			'scripts/a.ps1' = "one`n"
		})

		& git clone -q --depth 1 --branch main "file://$origin" $runner 2>&1 | Out-Null
		& git clone -q "file://$origin" $other 2>&1 | Out-Null
		Invoke-Git $other config user.email 'other@example.com' | Out-Null
		Invoke-Git $other config user.name 'other' | Out-Null

		if ($Meanwhile) { & $Meanwhile $other }

		Write-File (Join-Path $runner 'profile' 'README.md') "generated readme`n"
		Invoke-Git $runner add ./profile/README.md | Out-Null

		$scriptPath = Join-Path $dir 'step.sh'
		Set-Content -LiteralPath $scriptPath -Value (Get-StepScript -StepName 'Commit Changes') -NoNewline
		$env:GITHUB_REF_NAME = 'main'
		Push-Location $runner
		try {
			$output = & bash -e $scriptPath 2>&1 | Out-String
			$code = $LASTEXITCODE
		}
		finally {
			Pop-Location
			Remove-Item Env:GITHUB_REF_NAME -ErrorAction SilentlyContinue
		}

		$readme = Invoke-Git $origin show main:profile/README.md
		$scriptText = Invoke-Git $origin show main:scripts/a.ps1
		$subjects = @((Invoke-Git $origin log --format=%s main) -split "`n")
		return [pscustomobject]@{ Code = $code; Output = $output; Readme = $readme; Script = $scriptText; Subjects = $subjects }
	}
	finally {
		Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
	}
}

Test-Case -Name 'pushes the README when main has not moved' -Assertion {
	param($r)
	if ($r.Code -ne 0) { return 'the step failed on an unmoved branch.' }
	if ($r.Readme -ne 'generated readme') { return "main's README is '$($r.Readme)'." }
}

Test-Case -Name 'pushes the README on top of a commit that landed during generation' -Meanwhile {
	param($other)
	Write-File (Join-Path $other 'scripts' 'a.ps1') "two`n"
	Invoke-Git $other commit -q -am 'merged meanwhile' | Out-Null
	Invoke-Git $other push -q origin main | Out-Null
} -Assertion {
	param($r)
	if ($r.Code -ne 0) { return 'the push was rejected because main moved during generation.' }
	if ($r.Readme -ne 'generated readme') { return "main's README is '$($r.Readme)', not the generated one." }
	if ($r.Script -ne 'two') { return 'the commit that landed meanwhile is no longer on main.' }
	if ($r.Subjects[0] -ne '[skip ci][bot] Update README.md') { return "main's tip is '$($r.Subjects[0])'." }
}

Test-Case -Name 'the generated README wins over one another run pushed meanwhile' -Meanwhile {
	param($other)
	Write-File (Join-Path $other 'profile' 'README.md') "someone else's readme`n"
	Invoke-Git $other commit -q -am 'readme meanwhile' | Out-Null
	Invoke-Git $other push -q origin main | Out-Null
} -Assertion {
	param($r)
	if ($r.Code -ne 0) { return 'the step failed when the README itself had changed on main.' }
	if ($r.Readme -ne 'generated readme') { return "main's README is '$($r.Readme)', not the generated one." }
}

$script:Count++
$concurrency = $false
$cancels = $false
foreach ($line in $script:Lines) {
	if ($line -match '^concurrency:\s*$') { $concurrency = $true; continue }
	if ($concurrency -and $line -match '^\S') { break }
	if ($concurrency -and $line -match '^\s+cancel-in-progress:\s*true\s*$') { $cancels = $true }
}
if ($cancels) {
	Write-Host 'ok    a newer run cancels the one still generating' -ForegroundColor Green
}
else {
	$script:Failures++
	Write-Host 'FAIL  a newer run cancels the one still generating' -ForegroundColor Red
	Write-Host '      the top-level concurrency group does not set cancel-in-progress: true.' -ForegroundColor Red
}

Complete-Tests
