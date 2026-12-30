BeforeAll {
    $source = Join-Path $PSScriptRoot '..\CompilerFolderHandling\New-BcCompilerFolder.ps1'
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$parseErrors)
    if ($parseErrors) { throw ($parseErrors | Out-String) }
    $function = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'New-BcCompilerFolder'
    }, $false)
    . ([scriptblock]::Create($function.Extent.Text))

    function InitTelemetryScope {}
    function TrackException {}
    function TrackTrace {}
    function DetermineVsixFile { param($vsixFile) $vsixFile }
    function Download-Artifacts {}
    function Download-File { param($sourceUrl, $destinationFile) }
    function Expand-7zipArchive { param($Path, $DestinationPath) }
    function GetAppInfo { param($AppFiles, $compilerFolder, $cacheAppinfoPath) }

    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        $isWindows = $true
        $isLinux = $false
        $isMacOS = $false
    }
}

Describe 'New-BcCompilerFolder manifest-aware runtime fallback' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $appArtifacts = Join-Path $root 'artifacts\app'
        $platformArtifacts = Join-Path $root 'artifacts\platform'
        $modernDev = Join-Path $platformArtifacts 'ModernDev\program files\Microsoft Dynamics NAV\300\AL Development Environment'
        $serviceTier = Join-Path $platformArtifacts 'ServiceTier\program files\Microsoft Dynamics NAV\300\Service'
        $testAssemblies = Join-Path $platformArtifacts 'Test Assemblies'
        New-Item -ItemType Directory -Path $modernDev, $serviceTier,
            (Join-Path $testAssemblies 'Mock Assemblies'),
            (Join-Path $platformArtifacts 'Applications'),
            (Join-Path $appArtifacts 'Extensions'),
            (Join-Path $appArtifacts 'Applications.w1') -Force | Out-Null
        foreach ($file in @(
            (Join-Path $modernDev 'System.app'),
            (Join-Path $serviceTier 'Newtonsoft.Json.dll'),
            (Join-Path $testAssemblies 'Microsoft.Dynamics.Framework.UI.Client.dll')
        )) {
            Set-Content -Path $file -Value ''
        }
        Set-Content -Path (Join-Path $appArtifacts 'manifest.json') -Value '{"dotNetVersion":"10.0.0"}'
        $bcContainerHelperConfig = @{
            hostHelperFolder = Join-Path $root 'helper'
            MinimumDotNetRuntimeVersionStr = '6.0.0'
            MinimumDotNetRuntimeVersionUrl = 'https://example.invalid/dotnet-sdk-6.zip'
        }
        $dotNetRuntimeVersionInstalled = [version]'0.0.0'
        $script:netCoreVersions = @('10.0.1')
        $script:aspNetCoreVersions = @('10.0.1')
        $options = @{
            artifactUrl = 'https://example.invalid/sandbox/30.0.0.0/w1'
            containerName = 'test'
        }
        Mock Write-Host {}
        Mock Download-Artifacts { @($appArtifacts, $platformArtifacts) }
        Mock Test-Path { $script:netCoreVersions.Count -gt 0 } -ParameterFilter {
            $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App'
        }
        Mock Get-ChildItem {
            $script:netCoreVersions | ForEach-Object { [pscustomobject]@{ Name = $_ } }
        } -ParameterFilter { $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App' }
        Mock Test-Path { $script:aspNetCoreVersions -contains (Split-Path $Path -Leaf) } -ParameterFilter {
            $Path -like 'C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App\*'
        }
        Mock Download-File { Set-Content -Path $destinationFile -Value '' }
        Mock Expand-7zipArchive {
            if ($Path -like '*ALLanguage.vsix') {
                New-Item -ItemType Directory -Path (Join-Path $DestinationPath 'extension\bin') -Force | Out-Null
            }
            else {
                $shared = Join-Path $DestinationPath 'shared\Microsoft.NETCore.App\6.0.0'
                New-Item -ItemType Directory -Path $shared -Force | Out-Null
                Set-Content -Path (Join-Path $shared 'System.Runtime.dll') -Value 'fallback'
            }
        }
        Mock GetAppInfo { Set-Content -Path $cacheAppinfoPath -Value '{}' }
    }

    It 'avoids the .NET 6 fallback with only a complete .NET 10 pair installed (cache: <useCache>)' -ForEach @(
        @{ useCache = $false }
        @{ useCache = $true }
    ) {
        if ($useCache) { $options.cacheFolder = Join-Path $root 'cache' }
        $dotNetRuntimeVersionInstalled = $null
        $result = New-BcCompilerFolder @options

        Join-Path $result 'dlls\shared' | Should -Not -Exist
        (Get-Content (Join-Path $result 'manifest.json') -Raw | ConvertFrom-Json).dotNetVersion | Should -Be '10.0.0'
        Should -Invoke Download-File -Times 0
        Should -Invoke Expand-7zipArchive -Times 1 -Exactly -ParameterFilter { $Path -like '*ALLanguage.vsix' }
        $dotNetRuntimeVersionInstalled | Should -BeNullOrEmpty
    }

    It 'chooses the highest common version rather than an unpaired higher patch or another major' {
        $script:netCoreVersions += @('10.0.9', '10.0.10', '11.0.0', '10.0.11-preview.1')
        $script:aspNetCoreVersions += @('10.0.9', '11.0.0')
        $result = New-BcCompilerFolder @options

        Join-Path $result 'dlls\shared' | Should -Not -Exist
        Should -Invoke Download-File -Times 0
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {
            $Object -eq 'Using installed .NET 10.0.9 (artifact requires .NET 10)'
        }
    }

    It 'retains the fallback for <scenario>' -ForEach @(
        @{ scenario = 'missing ASP.NET runtime'; netCore = @('10.0.1'); aspNetCore = @() }
        @{ scenario = 'missing .NET runtime'; netCore = @(); aspNetCore = @('10.0.1') }
        @{ scenario = 'different patch versions'; netCore = @('10.0.1'); aspNetCore = @('10.0.2') }
        @{ scenario = 'different major'; netCore = @('9.0.1'); aspNetCore = @('9.0.1') }
    ) {
        $script:netCoreVersions = $netCore
        $script:aspNetCoreVersions = $aspNetCore
        $result = New-BcCompilerFolder @options

        Join-Path $result 'dlls\shared\Microsoft.NETCore.App\6.0.0\System.Runtime.dll' | Should -Exist
        Should -Invoke Download-File -Times 1 -Exactly -ParameterFilter {
            $sourceUrl -eq $bcContainerHelperConfig.MinimumDotNetRuntimeVersionUrl
        }
    }

    It 'preserves previous behavior with <metadata> metadata and installed runtime <installed>' -ForEach @(
        @{ metadata = 'absent'; installed = '0.0.0'; downloads = 1 }
        @{ metadata = 'empty'; installed = '0.0.0'; downloads = 1 }
        @{ metadata = 'absent'; installed = '8.0.1'; downloads = 0 }
        @{ metadata = 'empty'; installed = '8.0.1'; downloads = 0 }
    ) {
        $manifest = Join-Path $appArtifacts 'manifest.json'
        if ($metadata -eq 'absent') { Remove-Item $manifest }
        else { Set-Content -Path $manifest -Value '{}' }
        $dotNetRuntimeVersionInstalled = [version]$installed
        $result = New-BcCompilerFolder @options

        Test-Path (Join-Path $result 'dlls\shared') | Should -Be ([bool]$downloads)
        Should -Invoke Download-File -Times $downloads -Exactly
        Should -Invoke Get-ChildItem -Times 0 -ParameterFilter {
            $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App'
        }
    }

    It 'accepts a major-only manifest version' {
        Set-Content -Path (Join-Path $appArtifacts 'manifest.json') -Value '{"dotNetVersion":"10"}'
        $result = New-BcCompilerFolder @options
        Join-Path $result 'dlls\shared' | Should -Not -Exist
        Should -Invoke Download-File -Times 0
    }

    It 'warns and retains fallback behavior for invalid metadata' {
        Set-Content -Path (Join-Path $appArtifacts 'manifest.json') -Value '{"dotNetVersion":"invalid"}'
        $result = New-BcCompilerFolder @options
        Join-Path $result 'dlls\shared' | Should -Exist
        Should -Invoke Download-File -Times 1 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {
            $Object -like 'Warning: Could not resolve installed .NET runtime from manifest.json:*'
        }
    }

    It 'uses an existing cache manifest without downloading artifacts' {
        $options.cacheFolder = Join-Path $root 'cache'
        New-BcCompilerFolder @options | Out-Null
        Remove-Item -Path (Join-Path $appArtifacts 'manifest.json')
        $result = New-BcCompilerFolder @options

        Join-Path $result 'dlls\shared' | Should -Not -Exist
        Should -Invoke Download-Artifacts -Times 1 -Exactly
        Should -Invoke Download-File -Times 0
    }

    It 'does not repair an existing cached shared folder when a matching runtime becomes available' {
        $options.cacheFolder = Join-Path $root 'cache'
        $script:netCoreVersions = @()
        $script:aspNetCoreVersions = @()
        New-BcCompilerFolder @options | Out-Null
        $script:netCoreVersions = @('10.0.1')
        $script:aspNetCoreVersions = @('10.0.1')
        $result = New-BcCompilerFolder @options

        Get-Content (Join-Path $result 'dlls\shared\Microsoft.NETCore.App\6.0.0\System.Runtime.dll') | Should -Be 'fallback'
        Should -Invoke Download-File -Times 1 -Exactly
        Should -Invoke Test-Path -Times 1 -Exactly -ParameterFilter {
            $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App'
        }
    }
}
