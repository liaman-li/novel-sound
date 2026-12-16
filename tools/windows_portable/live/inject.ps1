# Apply only to a disposable copy used for the online reader test.
param([Parameter(Mandatory)][string]$Lib)
$ErrorActionPreference='Stop'
$main=Join-Path $Lib 'main.dart'
$reader=Join-Path $Lib 'pages/reader_page.dart'
$search=Join-Path $Lib 'pages/search_page.dart'
$entry=[IO.File]::ReadAllText($main)
$page=[IO.File]::ReadAllText($reader)
if (!$entry.Contains('WindowsPortableProfile.current.confirm();') -or
    !$page.Contains('_sourceChapters = widget.chapters;') -or
    $page.Contains('_liveReader = this;')) { throw 'Probe anchors changed' }
$entry="import 'portable_online.dart';" + [Environment]::NewLine + $entry.Replace('WindowsPortableProfile.current.confirm();','unawaited(onlineReaderTrial());')
$page=$page.Replace('_sourceChapters = widget.chapters;', '_liveReader = this; _sourceChapters = widget.chapters;')
$page+=[Environment]::NewLine + [IO.File]::ReadAllText("$PSScriptRoot/observer.inc")
Copy-Item -LiteralPath "$PSScriptRoot/online.inc" -Destination "$Lib/portable_online.dart"
[IO.File]::WriteAllText($reader,$page)
[IO.File]::AppendAllText($search,[Environment]::NewLine + [IO.File]::ReadAllText("$PSScriptRoot/search.inc"))
[IO.File]::WriteAllText($main,$entry)
