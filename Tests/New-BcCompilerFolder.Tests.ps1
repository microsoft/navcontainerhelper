BeforeAll {
    $source = Join-Path $PSScriptRoot '..\CompilerFolderHandling\New-BcCompilerFolder.ps1'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$null)
    $function = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'New-BcCompilerFolder'
    }, $true)
    . ([scriptblock]::Create($function.Extent.Text))

    function InitTelemetryScope {}
    function TrackException {}
    function TrackTrace {}
    function DetermineVsixFile {}
    function Download-Artifacts {}
    function Download-File { param($sourceUrl, $destinationFile) }
    function Expand-7zipArchive { param($Path, $DestinationPath) }
    function GetAppInfo { param($AppFiles, $compilerFolder, $cacheAppinfoPath) }
}

Describe 'New-BcCompilerFolder runtime fallback' {
    BeforeEach {
        Set-StrictMode -Version 2.0
        $ErrorActionPreference = 'Stop'
        $caseFolder = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $bcContainerHelperConfig = @{
            hostHelperFolder = Join-Path $caseFolder 'host'
            MinimumDotNetRuntimeVersionStr = '6.0.16'
            MinimumDotNetRuntimeVersionUrl = 'https://example.test/dotnet-sdk-6.0.408.zip'
        }
        $script:dotNetRuntimeVersionInstalled = $null
        if ($PSVersionTable.PSVersion.Major -lt 6) {
            $isWindows = $true
            $isLinux = $false
            $isMacOS = $false
        }
        $appArtifactPath = Join-Path $caseFolder 'app'
        $platformArtifactPath = Join-Path $caseFolder 'platform'
        $servicePath = Join-Path $platformArtifactPath 'ServiceTier\program files\Microsoft Dynamics NAV\300\Service'
        $modernDevPath = Join-Path $platformArtifactPath 'ModernDev\program files\Microsoft Dynamics NAV\300\AL Development Environment'
        $testAssembliesPath = Join-Path $platformArtifactPath 'Test Assemblies'
        $cacheFolder = Join-Path $caseFolder 'cache'
        New-Item -ItemType Directory -Force -Path $appArtifactPath, $servicePath, $modernDevPath,
            (Join-Path $testAssembliesPath 'Mock Assemblies'), (Join-Path $appArtifactPath 'Applications'),
            (Join-Path $platformArtifactPath 'Applications') | Out-Null
        Set-Content (Join-Path $appArtifactPath 'manifest.json') '{"dotNetVersion":"10.0.0"}'
        Set-Content (Join-Path $servicePath 'Newtonsoft.Json.dll') ''
        Set-Content (Join-Path $modernDevPath 'System.app') ''
        Set-Content (Join-Path $testAssembliesPath 'Microsoft.Dynamics.Framework.UI.Client.dll') ''
        $parameters = @{
            artifactUrl = 'https://example.test/sandbox/30.0.0.0/w1'
            containerName = 'runtime-test'
        }
        $script:coreVersions = @('10.0.16')
        $script:aspVersions = @('10.0.16')
        Mock InitTelemetryScope {}
        Mock TrackException {}
        Mock TrackTrace {}
        Mock DetermineVsixFile { '' }
        Mock Write-Host {}
        Mock Download-Artifacts { @($appArtifactPath, $platformArtifactPath) }
        Mock Download-File { Set-Content $destinationFile '' }
        Mock Expand-7zipArchive {
            New-Item -ItemType Directory -Force -Path (Join-Path $DestinationPath 'shared') | Out-Null
        } -ParameterFilter { $Path -like '*.zip' }
        Mock Expand-7zipArchive {} -ParameterFilter { $Path -like '*.vsix' }
        Mock GetAppInfo { Set-Content $cacheAppinfoPath '{}' }
        Mock Test-Path { $true } -ParameterFilter { $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App' }
        Mock Get-ChildItem {
            $script:coreVersions | ForEach-Object { [pscustomobject]@{ Name = $_ } }
        } -ParameterFilter { $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App' }
        Mock Test-Path {
            (Split-Path $Path -Leaf) -in $script:aspVersions
        } -ParameterFilter { $Path -like 'C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App\*' }
    }

    It 'does not download the fallback with .NET 10 installed (<layout>)' -ForEach @(
        @{ layout = 'fresh compiler folder' }
        @{ layout = 'new cache' }
        @{ layout = 'existing cache' }
    ) {
        if ($layout -ne 'fresh compiler folder') {
            $parameters.cacheFolder = $cacheFolder
        }
        if ($layout -eq 'existing cache') {
            New-Item -ItemType Directory -Force -Path (Join-Path $cacheFolder 'symbols'),
                (Join-Path $cacheFolder 'compiler'), (Join-Path $cacheFolder 'dlls') | Out-Null
            Copy-Item (Join-Path $appArtifactPath 'manifest.json') $cacheFolder
        }

        $result = New-BcCompilerFolder @parameters

        Should -Invoke Download-File -Times 0
        Join-Path $result 'dlls\shared' | Should -Not -Exist
        Join-Path $result 'manifest.json' | Should -Exist
        $script:dotNetRuntimeVersionInstalled | Should -BeNullOrEmpty
        if ($layout -eq 'existing cache') {
            Should -Invoke Download-Artifacts -Times 0
        }
    }

    It 'keeps the fallback when the matching ASP.NET Core runtime is missing' {
        $script:aspVersions = @('8.0.16')

        $result = New-BcCompilerFolder @parameters

        Should -Invoke Download-File -Times 1 -Exactly -ParameterFilter {
            $sourceUrl -eq $bcContainerHelperConfig.MinimumDotNetRuntimeVersionUrl
        }
        Join-Path $result 'dlls\shared' | Should -Exist
    }

    It 'keeps the fallback when only a different runtime major is installed' {
        $script:coreVersions = @('9.0.16')
        $script:aspVersions = @('9.0.16')

        New-BcCompilerFolder @parameters | Out-Null

        Should -Invoke Download-File -Times 1 -Exactly
    }

    It 'preserves the legacy decision without runtime metadata (<metadata>, <legacyVersion>)' -ForEach @(
        @{ metadata = 'missing manifest'; legacyVersion = $null; downloads = 1 }
        @{ metadata = 'missing property'; legacyVersion = $null; downloads = 1 }
        @{ metadata = 'missing manifest'; legacyVersion = '8.0.16'; downloads = 0 }
        @{ metadata = 'missing property'; legacyVersion = '8.0.16'; downloads = 0 }
    ) {
        $script:dotNetRuntimeVersionInstalled = if ($legacyVersion) { [System.Version]$legacyVersion } else { $null }
        if ($metadata -eq 'missing manifest') {
            Remove-Item (Join-Path $appArtifactPath 'manifest.json')
        }
        else {
            Set-Content (Join-Path $appArtifactPath 'manifest.json') '{}'
        }

        New-BcCompilerFolder @parameters | Out-Null

        Should -Invoke Download-File -Times $downloads -Exactly
        Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like 'Warning:*' }
    }

    It 'warns and preserves fallback for malformed metadata (<manifest>)' -ForEach @(
        @{ manifest = '{invalid json' }
        @{ manifest = '{"dotNetVersion":"invalid"}' }
    ) {
        Set-Content (Join-Path $appArtifactPath 'manifest.json') $manifest

        New-BcCompilerFolder @parameters | Out-Null

        Should -Invoke Download-File -Times 1 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like 'Warning:*manifest.json*' }
    }

    It 'honors the configured minimum even with a matching installed runtime' {
        $bcContainerHelperConfig.MinimumDotNetRuntimeVersionStr = '10.0.17'

        New-BcCompilerFolder @parameters | Out-Null

        Should -Invoke Download-File -Times 1 -Exactly
    }

    It 'ignores non-version runtime directory names' {
        $script:coreVersions = @('not-a-version', '10.0.16')

        New-BcCompilerFolder @parameters | Out-Null

        Should -Invoke Download-File -Times 0
    }

    It 'leaves existing shared runtime caches unchanged' {
        $parameters.cacheFolder = $cacheFolder
        New-Item -ItemType Directory -Force -Path (Join-Path $cacheFolder 'symbols'),
            (Join-Path $cacheFolder 'compiler'), (Join-Path $cacheFolder 'dlls\shared') | Out-Null
        Copy-Item (Join-Path $appArtifactPath 'manifest.json') $cacheFolder

        $result = New-BcCompilerFolder @parameters

        Should -Invoke Download-File -Times 0
        Should -Invoke Get-ChildItem -Times 0 -ParameterFilter { $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App' }
        Join-Path $result 'dlls\shared' | Should -Exist
    }

    It 'does not add runtime fallback for artifacts older than BC22' {
        $parameters.artifactUrl = 'https://example.test/sandbox/21.0.0.0/w1'

        New-BcCompilerFolder @parameters | Out-Null

        Should -Invoke Download-File -Times 0
        Should -Invoke Get-ChildItem -Times 0 -ParameterFilter { $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App' }
    }
}
