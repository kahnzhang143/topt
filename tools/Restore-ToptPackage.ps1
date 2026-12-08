#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess=$true)]
param([Parameter(Mandatory=$true)][string]$InstallDir)
$ErrorActionPreference='Stop'
$current=(Resolve-Path -LiteralPath $InstallDir).Path
$receipt=Get-Content -LiteralPath (Join-Path $current 'previous-release.json') -Raw|ConvertFrom-Json
$previous=[IO.Path]::GetFullPath([string]$receipt.previous)
if(-not $receipt.previous -or -not(Test-Path -LiteralPath (Join-Path $previous '.topt-install.json'))){throw 'No marked previous release is available.'}
if([IO.Path]::GetDirectoryName($previous)-ne[IO.Path]::GetDirectoryName($current)){throw 'Previous release must be a sibling of the current install.'}
foreach($path in @($current,$previous)){if(((Get-Item -LiteralPath $path).Attributes-band[IO.FileAttributes]::ReparsePoint)-ne 0){throw 'Linked install directories are refused.'}}
if(-not $PSCmdlet.ShouldProcess($current,'Restore the marked previous release; keep the current release as a backup')){return}
$backup=$current+'-before-rollback-'+[guid]::NewGuid().ToString('N')
[IO.Directory]::Move($current,$backup)
try{[IO.Directory]::Move($previous,$current)}catch{try{[IO.Directory]::Move($backup,$current)}catch{Write-Warning ('Recovery failed; backup is preserved at '+$backup)};throw}
Write-Output @{current=$current;preserved=$backup;note='Runtime only; user config/session/memory data was not removed.'}
