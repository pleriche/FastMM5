<#
  RunTests.ps1 - builds and runs the FastMM5 test suite.

  Every test program is a console application that exits with 0 when all of its
  checks passed, so this script only has to build it, run it and look at the exit
  code.  The summary at the end lists one line per test per target, and the exit
  code of the script is the number of failed runs, so it can serve as a CI step
  as it is.  A test that does not finish within -TimeoutSeconds is killed and
  counted as failed, so a deadlock or a crash dialog fails the run instead of
  hanging it.

  Which compilers are used:

    1. The installations listed in CompilerPaths.txt next to this script, if that
       file exists - one installation root per line, optionally "Name = Path".
       All of them are used.  The file is in .gitignore, so a local setup never
       shows up as a change.
    2. Otherwise the installed versions are found automatically (from the
       registry, and from %EmbarcaderoRoot% if it is set) and the newest one is
       used.  -AllCompilers uses all of them instead.

  Usage:
      pwsh -File RunTests.ps1                      # newest installed compiler, Win32 and Win64
      pwsh -File RunTests.ps1 -AllCompilers        # every installation that was found
      pwsh -File RunTests.ps1 -Only 23.0           # one specific installation
      pwsh -File RunTests.ps1 -Platforms Win32     # one platform only
      pwsh -File RunTests.ps1 -Quick               # shorter stress runs
      pwsh -File RunTests.ps1 -PurePascal          # build FastMM5 without assembler (its Pascal code paths)
      pwsh -File RunTests.ps1 -VerboseOutput       # full output of every test
      pwsh -File RunTests.ps1 -ListCompilers       # only report what was found
      pwsh -File RunTests.ps1 -TimeoutSeconds 600  # time limit per test run (default 300, 0 = none)
#>

param(
  [string]$Only = '',
  [string[]]$Platforms = @('Win32', 'Win64'),
  [switch]$AllCompilers,
  [switch]$Quick,
  [switch]$PurePascal,
  [switch]$VerboseOutput,
  [switch]$ListCompilers,
  [int]$TimeoutSeconds = 300
)

$ErrorActionPreference = 'Stop'
$srcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir = Split-Path -Parent $srcDir
$work = Join-Path ([IO.Path]::GetTempPath()) 'FastMM5Tests'
$compilerPathsFile = Join-Path $srcDir 'CompilerPaths.txt'

# The tests, with the arguments to run them with.  The stress tests take a while,
# so -Quick shortens them;  the others ignore their arguments.  A test with
# debugLibrary set gets the path of the debug support library as its first
# argument.  A test with testLibrary set gets the path of that library, which is
# built from the .dpr of that name in this directory, as its first argument.  A
# test that is listed more than once is built once and run once per entry.
#
# DoubleFree runs once per block size class (small, medium and large), since
# each class has its own double free guard.  MultiThreadStress runs in debug
# mode, in normal mode, and in normal mode with blocks of up to 1 MB, so that
# large blocks are included (blocks larger than about 546 KB are large blocks).
$Tests = @(
  @{ name = 'FastMM5Test_DebugMode';          args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_SizeClasses';        args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_UsagePerSizeClass';  args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_ModeTransition';     args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_EraseModes';         args = @('20000');     quickArgs = @('5000') }
  @{ name = 'FastMM5Test_DoubleFree';         args = @('2000');      quickArgs = @('2000') }
  @{ name = 'FastMM5Test_DoubleFree';         args = @('50000');     quickArgs = @('50000') }
  @{ name = 'FastMM5Test_DoubleFree';         args = @('1000000');   quickArgs = @('1000000') }
  @{ name = 'FastMM5Test_ScanCoverage';       args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_ScanHeaderBounds';   args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_ScanRace';           args = @('10', '4');   quickArgs = @('3', '4') }
  @{ name = 'FastMM5Test_LeakCheckTimeout';   args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_LeakCheckBadHeader'; args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_StateSizeClasses';   args = @();            quickArgs = @() }
  @{ name = 'FastMM5Test_MultiThreadStress';  args = @('4', '20000', '70000', '1', '1')
                                              quickArgs = @('4', '5000', '70000', '1', '1') }
  @{ name = 'FastMM5Test_MultiThreadStress';  args = @('4', '20000', '70000', '0', '1')
                                              quickArgs = @('4', '5000', '70000', '0', '1') }
  @{ name = 'FastMM5Test_MultiThreadStress';  args = @('4', '2000', '1000000', '0', '1')
                                              quickArgs = @('4', '500', '1000000', '0', '1') }
  @{ name = 'FastMM5Test_StackTraces';        args = @();            quickArgs = @(); debugLibrary = $true }
  @{ name = 'FastMM5Test_LastError';          args = @();            quickArgs = @()
                                              testLibrary = 'FastMM5Test_LastErrorLibrary' }
  @{ name = 'FastMM5Test_StrategySwitch';     args = @('5000', '8'); quickArgs = @('1000', '8') }
  @{ name = 'FastMM5Test_EarlyDebugMode';     args = @();            quickArgs = @()
                                              defines = @('FastMM_DisableAutomaticInstall') }
)

# -PurePascal builds FastMM5 without assembler, in the tests and in the test
# libraries.  (The debug support library does not contain FastMM5.)  A test with
# defines set is built with those conditional defines as well.
$fastMMDefineNames = @()
if ($PurePascal) { $fastMMDefineNames = @('PurePascal') }

# Returns the -D switch for the given conditional defines:  one switch, with the
# defines separated by semicolons, or nothing if there are none.
function Get-DefineSwitch([string[]]$Names) {
  $Names = @($Names | Where-Object { $_ })
  if ($Names.Count -eq 0) { return @() }
  return @('-D' + ($Names -join ';'))
}
$fastMMDefines = @(Get-DefineSwitch $fastMMDefineNames)

# The runs of a test that is listed more than once are told apart by their
# arguments in the output.
$repeatedTests = @($Tests | Group-Object { $_.name } | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })

$debugLibrarySource = Join-Path $rootDir 'FullDebugMode DLL\FastMM_FullDebugMode.dpr'
# The debug support library source includes "{$R *.res}", but the .res file is
# not in the repository, because the IDE generates it.  So the build gets an
# empty .res file through the resource search path instead.  It consists of the
# empty entry that every .res file starts with, and nothing else.
$emptyResourceFile = [byte[]](0,0,0,0, 0x20,0,0,0, 0xFF,0xFF,0,0, 0xFF,0xFF,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0)

# A sortable numeric key from a version string like "23.0" or "10.4".  Parsed by
# hand rather than cast to a number, because a cast would depend on the locale's
# decimal separator.
function Get-VersionKey([string]$version) {
  $parts = $version -split '[.,]'
  $major = 0
  $minor = 0
  [void][int]::TryParse($parts[0], [ref]$major)
  if ($parts.Count -gt 1) { [void][int]::TryParse($parts[1], [ref]$minor) }
  return $major * 1000 + $minor
}

# An installation is usable if it has a 32 bit compiler.  The Win64 compiler is
# checked per platform later, since old versions do not have one.
function New-Installation([string]$name, [string]$root, [string]$version, [string]$compilerVersion, [int]$sortKey) {
  if (-not $root) { return $null }
  $root = $root.TrimEnd('\')
  if (-not (Test-Path (Join-Path $root 'bin\dcc32.exe'))) { return $null }
  return [pscustomobject]@{
    Name            = $name
    Root            = $root
    Version         = $version
    CompilerVersion = $compilerVersion
    SortKey         = $sortKey
  }
}

function Read-CompilerPathsFile {
  $result = New-Object System.Collections.Generic.List[object]
  foreach ($line in (Get-Content -LiteralPath $compilerPathsFile)) {
    $text = $line.Trim()
    if (($text -eq '') -or $text.StartsWith('#') -or $text.StartsWith(';')) { continue }

    $name = ''
    $path = $text
    # "Name = Path".  Only split on an "=" that comes before any colon, so that a
    # bare path such as C:\Delphi\13.1 is never taken apart.
    $equals = $text.IndexOf('=')
    $colon = $text.IndexOf(':')
    if (($equals -gt 0) -and (($colon -lt 0) -or ($equals -lt $colon))) {
      $name = $text.Substring(0, $equals).Trim()
      $path = $text.Substring($equals + 1).Trim()
    }
    $path = [Environment]::ExpandEnvironmentVariables($path).Trim('"')
    if ($name -eq '') { $name = Split-Path -Leaf $path }

    $install = New-Installation $name $path '' '' $result.Count
    if ($install) {
      $result.Add($install)
    } else {
      Write-Host "  CompilerPaths.txt: no bin\dcc32.exe under '$path' - entry ignored"
    }
  }
  return $result
}

function Find-Installations {
  $found = [ordered]@{}   # lowercased root -> installation

  # The registry is the reliable source:  every Delphi since 2005 registers its
  # root directory under its IDE version number, and ProductVersion there is the
  # number the CompilerVersion define in the sources uses.
  $keys = @(
    'HKCU:\SOFTWARE\Embarcadero\BDS',
    'HKLM:\SOFTWARE\Embarcadero\BDS',
    'HKLM:\SOFTWARE\WOW6432Node\Embarcadero\BDS'
  )
  foreach ($key in $keys) {
    if (-not (Test-Path $key)) { continue }
    foreach ($child in (Get-ChildItem $key -ErrorAction SilentlyContinue)) {
      $props = Get-ItemProperty $child.PSPath -ErrorAction SilentlyContinue
      if (-not $props) { continue }
      $version = $child.PSChildName
      $install = New-Installation $version $props.RootDir $version `
        ([string]$props.ProductVersion) (Get-VersionKey $version)
      if ($install) {
        $lookup = $install.Root.ToLowerInvariant()
        if (-not $found.Contains($lookup)) { $found[$lookup] = $install }
      }
    }
  }

  # %EmbarcaderoRoot% points at the shared Studio directory, with one numbered
  # subdirectory per version.  Only contributes on machines where the registry
  # did not answer.
  if ($env:EmbarcaderoRoot) {
    $studio = Join-Path ($env:EmbarcaderoRoot.Trim('"')) 'Studio'
    if (Test-Path $studio) {
      foreach ($dir in (Get-ChildItem $studio -Directory -ErrorAction SilentlyContinue)) {
        $install = New-Installation $dir.Name $dir.FullName $dir.Name '' (Get-VersionKey $dir.Name)
        if ($install) {
          $lookup = $install.Root.ToLowerInvariant()
          if (-not $found.Contains($lookup)) { $found[$lookup] = $install }
        }
      }
    }
  }

  return @($found.Values | Sort-Object -Property SortKey -Descending)
}

function Get-CompilerInfo($install, [string]$platform) {
  if ($platform -eq 'Win64') {
    $exe = Join-Path $install.Root 'bin\dcc64.exe'
    $lib = Join-Path $install.Root 'lib\win64\release'
  } else {
    $exe = Join-Path $install.Root 'bin\dcc32.exe'
    $lib = Join-Path $install.Root 'lib\win32\release'
  }
  # Versions before the platform aware layout keep the RTL directly in "lib".
  if (-not (Test-Path $lib)) {
    $flat = Join-Path $install.Root 'lib'
    if (Test-Path $flat) { $lib = $flat }
  }
  return @{ exe = $exe; lib = $lib }
}

function Format-Installation($install) {
  $text = $install.Name
  if ($install.CompilerVersion) { $text += " (compiler version $($install.CompilerVersion))" }
  return "$text  $($install.Root)"
}

# Runs a test program and returns its output lines and exit code.  If it does not
# finish within the time limit it is killed, and TimedOut is set instead.
function Invoke-TestProgram([string]$exe, [string[]]$arguments, [int]$timeoutSeconds) {
  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $exe
  # Quote every argument, since the paths may contain spaces.  None of the
  # arguments contains a double quote or ends with a backslash.
  $quoted = @()
  foreach ($argument in $arguments) { $quoted += '"' + $argument + '"' }
  $startInfo.Arguments = $quoted -join ' '
  # The same working directory that "& $exe" would use.
  $startInfo.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true

  $process = [System.Diagnostics.Process]::Start($startInfo)
  try {
    # Read both streams while the test runs:  a test that filled a pipe buffer
    # would otherwise block, and never finish.
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()

    if ($timeoutSeconds -gt 0) { $limit = $timeoutSeconds * 1000 } else { $limit = -1 }
    $timedOut = -not $process.WaitForExit($limit)
    if ($timedOut) {
      try { $process.Kill() } catch { }
      [void]$process.WaitForExit(10000)
    }

    $text = ($stdout.Result + $stderr.Result).TrimEnd("`r", "`n")
    if ($timedOut) { $exitCode = $null } else { $exitCode = $process.ExitCode }
    return [pscustomobject]@{
      Output   = @($text -split "`r?`n")
      ExitCode = $exitCode
      TimedOut = $timedOut
    }
  } finally {
    $process.Dispose()
  }
}

# --------------------------------------------------------- select the compilers

$fromFile = Test-Path $compilerPathsFile
if ($fromFile) {
  Write-Host "Using the installations listed in $compilerPathsFile"
  $installations = @(Read-CompilerPathsFile)
} else {
  $installations = @(Find-Installations)
}

if ($installations.Count -eq 0) {
  Write-Host 'No usable Delphi installation found.'
  Write-Host "Create $compilerPathsFile with one installation root per line, for example:"
  Write-Host '    C:\Program Files (x86)\Embarcadero\Studio\23.0'
  exit 1
}

if ($Only) {
  $selected = @($installations | Where-Object { $_.Name -eq $Only })
  if ($selected.Count -eq 0) {
    Write-Host "No installation named '$Only'.  Available:"
    $installations | ForEach-Object { Write-Host "    $(Format-Installation $_)" }
    exit 1
  }
} elseif ($AllCompilers -or $fromFile) {
  # An explicit list in CompilerPaths.txt means "use all of these";  an
  # automatically detected list defaults to the newest, which is the common case.
  $selected = $installations
} else {
  $selected = @($installations[0])
}

if ($ListCompilers -or $VerboseOutput) {
  Write-Host 'Delphi installations found (* = selected):'
  foreach ($install in $installations) {
    $mark = ' '
    if ($selected -contains $install) { $mark = '*' }
    Write-Host "  $mark $(Format-Installation $install)"
  }
  if ($ListCompilers) { exit 0 }
}

# ------------------------------------------------------------- build and run

if (-not (Test-Path $work)) { New-Item -ItemType Directory -Path $work | Out-Null }
$results = New-Object System.Collections.Generic.List[object]

foreach ($install in $selected) {
  foreach ($platform in $Platforms) {
    $info = Get-CompilerInfo $install $platform
    if (-not (Test-Path $info.exe)) {
      Write-Host ''
      Write-Host "[$($install.Name)/$platform] no compiler at $($info.exe) - skipped"
      continue
    }

    # The target as it is shown in the output and the summary.
    $target = $platform
    if ($PurePascal) { $target = "$platform PurePascal" }

    $outDir = Join-Path $work "$($install.Name)-$($target -replace ' ', '-')"
    if (Test-Path $outDir) { Remove-Item $outDir -Recurse -Force }
    New-Item -ItemType Directory -Path $outDir | Out-Null

    Write-Host ''
    Write-Host "===================== $(Format-Installation $install) / $target ====================="

    # Build the debug support library.  It is built without a stack tracing
    # library (ModuleAndOffsetOnly), so that the JCL is not needed.  It goes into
    # a directory of its own, so that the other tests do not load it when they
    # enter debug mode.
    $dllDir = Join-Path $outDir 'DebugSupportLibrary'
    New-Item -ItemType Directory -Path $dllDir | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $dllDir 'FastMM_FullDebugMode.res'), $emptyResourceFile)
    if ($platform -eq 'Win64') { $dllName = 'FastMM_FullDebugMode64.dll' } else { $dllName = 'FastMM_FullDebugMode.dll' }
    $dllPath = Join-Path $dllDir $dllName
    $dllBuildOutput = & $info.exe -B -Q -DModuleAndOffsetOnly "-U$($info.lib)" "-O$($info.lib)" "-R$dllDir" `
      '-NSSystem;System.Win;Winapi' "-N$dllDir" "-E$dllDir" $debugLibrarySource 2>&1

    $buildOutputs = @{}
    $libraryBuildOutputs = @{}
    foreach ($test in $Tests) {
      $dpr = Join-Path $srcDir "$($test.name).dpr"
      $exe = Join-Path $outDir "$($test.name).exe"

      # @() keeps a single argument an array:  splatting a plain string would pass
      # each of its characters as a separate argument.
      $testArgs = @(if ($Quick) { $test.quickArgs } else { $test.args })
      $label = $test.name
      if ($repeatedTests -contains $test.name) { $label = "$label $($testArgs -join ' ')" }

      # A test that is listed more than once is only built for its first entry.
      if (-not $buildOutputs.ContainsKey($test.name)) {
        # Compile from the source directory:  the "in 'FastMM_TestUtils.pas'"
        # clause is resolved relative to the current directory, not to the .dpr.
        # -O gives the object file search path.  Nothing here links an .obj, but it
        # costs nothing and lets the same command line serve compilers whose RTL
        # declares external routines from .obj files.
        $testDefines = @(Get-DefineSwitch (@($fastMMDefineNames) + @($test.defines)))
        Push-Location $srcDir
        try {
          $buildOutputs[$test.name] = & $info.exe -B -Q "-U$($srcDir);$($rootDir);$($info.lib)" `
            "-O$($info.lib)" '-NSSystem;System.Win;Winapi;Vcl' "-N$outDir" "-E$outDir" @testDefines $dpr 2>&1
        } finally { Pop-Location }
      }
      $buildOutput = $buildOutputs[$test.name]

      # A test library is built like a test, the first time a test needs it.
      if ($test.testLibrary) {
        $libraryPath = Join-Path $outDir "$($test.testLibrary).dll"
        if (-not $libraryBuildOutputs.ContainsKey($test.testLibrary)) {
          Push-Location $srcDir
          try {
            $libraryBuildOutputs[$test.testLibrary] = & $info.exe -B -Q "-U$($srcDir);$($rootDir);$($info.lib)" `
              "-O$($info.lib)" '-NSSystem;System.Win;Winapi;Vcl' "-N$outDir" "-E$outDir" @fastMMDefines `
              (Join-Path $srcDir "$($test.testLibrary).dpr") 2>&1
          } finally { Pop-Location }
        }
      }

      $built = Test-Path $exe
      if ($built -and $test.debugLibrary -and (-not (Test-Path $dllPath))) {
        $built = $false
        $buildOutput = $dllBuildOutput
      }
      if ($built -and $test.testLibrary -and (-not (Test-Path $libraryPath))) {
        $built = $false
        $buildOutput = $libraryBuildOutputs[$test.testLibrary]
      }
      if (-not $built) {
        Write-Host ("  {0,-50} BUILD FAILED" -f $label)
        $buildOutput | Select-Object -Last 5 | ForEach-Object { Write-Host "      $_" }
        $results.Add([pscustomobject]@{ Compiler = $install.Name; Platform = $target; Test = $label; Outcome = 'build failed' })
        continue
      }

      if ($test.debugLibrary) { $testArgs = @($dllPath) + $testArgs }
      if ($test.testLibrary) { $testArgs = @($libraryPath) + $testArgs }
      $run = Invoke-TestProgram $exe $testArgs $TimeoutSeconds
      $output = $run.Output
      $code = $run.ExitCode
      if ($VerboseOutput) { $output | ForEach-Object { Write-Host "      $_" } }

      if ($run.TimedOut) {
        Write-Host ("  {0,-50} TIMED OUT after {1} s" -f $label, $TimeoutSeconds)
        # The last lines show how far the test got before it hung.
        $output | Select-Object -Last 10 | ForEach-Object { Write-Host "      $_" }
        $results.Add([pscustomobject]@{ Compiler = $install.Name; Platform = $target; Test = $label; Outcome = 'timed out' })
      } elseif ($code -eq 0) {
        $summary = ($output | Select-String -Pattern '^PASSED' | Select-Object -Last 1)
        Write-Host ("  {0,-50} ok    {1}" -f $label, $summary)
        $results.Add([pscustomobject]@{ Compiler = $install.Name; Platform = $target; Test = $label; Outcome = 'passed' })
      } else {
        Write-Host ("  {0,-50} FAILED (exit code {1})" -f $label, $code)
        # Show what failed, so a red run is diagnosable without rerunning it.
        $output | Select-String -Pattern 'FAIL' | ForEach-Object { Write-Host "      $_" }
        $results.Add([pscustomobject]@{ Compiler = $install.Name; Platform = $target; Test = $label; Outcome = "failed ($code)" })
      }
    }
  }
}

Write-Host ''
Write-Host '===================== Summary ====================='
if ($results.Count -eq 0) {
  Write-Host 'No test ran - none of the selected installations had a usable compiler.'
  exit 1
}
$failed = @($results | Where-Object { $_.Outcome -ne 'passed' })
Write-Host ("{0} of {1} test runs passed." -f ($results.Count - $failed.Count), $results.Count)
foreach ($f in $failed) {
  Write-Host ("  {0}/{1}  {2}  {3}" -f $f.Compiler, $f.Platform, $f.Test, $f.Outcome)
}
Write-Host ''
Write-Host "Build artifacts are in: $work"
exit $failed.Count
