BeforeAll {
    $source = Join-Path $PSScriptRoot '..\ContainerHandling\Flush-ContainerHelperCache.ps1'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$null)
    # Exercise selection and retention without acquiring the host-wide maintenance mutex.
    $maintenance = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.TryStatementAst] -and
        $node.Body.Statements.Extent.Text -contains '$artifactsCacheFolder = $bcContainerHelperConfig.bcartifactsCacheFolder'
    }, $true)
    $statements = @($maintenance.Body.Statements)
    $first = 0
    while ($first -lt $statements.Count -and $statements[$first].Extent.Text -ne '$artifactsCacheFolder = $bcContainerHelperConfig.bcartifactsCacheFolder') {
        $first++
    }
    if ($first -eq $statements.Count) { throw 'Cache maintenance block was not found.' }
    $maintenanceBlock = [scriptblock]::Create(($statements[$first..($statements.Count - 1)].Extent.Text -join "`n"))
    function docker { throw 'Unexpected unmocked Docker call.' }
    function Get-BestGenericImageName {}
}

Describe 'Flush-ContainerHelperCache cache selection' {
    BeforeEach {
        $bcContainerHelperConfig = @{
            hostHelperFolder = $TestDrive
            bcartifactsCacheFolder = Join-Path $TestDrive 'artifacts'
            BcNuGetCacheFolder = Join-Path $TestDrive 'nuget'
        }
        $keepDays = 5
        $script:selectedFolders = @()
        Mock Write-Host {}
        Mock Test-Path { $false }
        Mock Get-Item { $script:selectedFolders += $Path }
        Mock Get-ChildItem { throw 'Unexpected filesystem enumeration.' }
        Mock Remove-Item { throw 'Unexpected resource deletion.' }
        Mock Get-BestGenericImageName { 'generic:latest' }
        Mock docker {}
        Mock Push-Location {}
        Mock Pop-Location {}
        Mock Resolve-Path { 'compiler\old' }
        Mock Test-Path { $true } -ParameterFilter { $Path -eq (Join-Path $TestDrive 'compiler') }
        Mock Get-ChildItem {
            @(
                [pscustomobject]@{ PSIsContainer = $true; CreationTimeUtc = [datetime]::UtcNow.AddDays(-10); FullName = (Join-Path $TestDrive 'compiler\old') }
                [pscustomobject]@{ PSIsContainer = $true; CreationTimeUtc = [datetime]::UtcNow; FullName = (Join-Path $TestDrive 'compiler\recent') }
            )
        } -ParameterFilter { $Path -eq (Join-Path $TestDrive 'compiler') }
    }

    It 'flushes explicitly selected <cache> folders' -ForEach @(
        @{ cache = 'calSourceCache'; expected = @('extensions\original-*-??', 'extensions\original-*-??-newsyntax') }
        @{ cache = 'filesCache'; expected = @('*-??-files') }
        @{ cache = 'alSourceCache'; expected = @('extensions\original-*-??-al') }
        @{ cache = 'applicationCache'; expected = @('extensions\applications-*-??', 'extensions\sandbox-applications-*-??', 'extensions\onprem-applications-*-??') }
        @{ cache = 'bakFolderCache'; expected = @('sandbox-*-bakfolders', 'onprem-*-bakfolders') }
        @{ cache = 'compilerFolders'; expected = @('compiler\old') }
    ) {
        & $maintenanceBlock
        $script:selectedFolders.Count | Should -Be $expected.Count
        foreach ($folder in $expected) {
            $script:selectedFolders | Should -Contain (Join-Path $TestDrive $folder)
        }
        Should -Invoke docker -Times 0
    }

    It 'retains all AL-Go cache categories without compiler or stopped-container sweeps (<casing>)' -ForEach @(
        @{ casing = 'documented' }
        @{ casing = 'lowercase' }
        @{ casing = 'uppercase' }
    ) {
        $cache = 'calSourceCache,filesCache,bcartifacts,alSourceCache,applicationCache,bakFolderCache,bcnuget,images'
        if ($casing -eq 'lowercase') { $cache = $cache.ToLowerInvariant() }
        if ($casing -eq 'uppercase') { $cache = $cache.ToUpperInvariant() }
        & $maintenanceBlock
        $selectedByExplicitList = @($script:selectedFolders)
        $selectedByExplicitList.Count | Should -Be 9
        Should -Invoke Test-Path -Times 1 -ParameterFilter { $Path -eq $bcContainerHelperConfig.bcartifactsCacheFolder }
        Should -Invoke Test-Path -Times 1 -ParameterFilter { $Path -eq $bcContainerHelperConfig.BcNuGetCacheFolder }
        Should -Invoke Get-ChildItem -Times 0
        Should -Invoke docker -Times 1 -ParameterFilter { $args[0] -eq 'image' -and $args[1] -eq 'prune' -and $args[3] -eq '--filter' -and $args[4] -eq 'until=120h' }
        Should -Invoke docker -Times 0 -ParameterFilter { $args[0] -eq 'container' -or $args[0] -eq 'rm' }

        $script:selectedFolders = @()
        $cache = 'all'
        & $maintenanceBlock
        $script:selectedFolders.Count | Should -Be ($selectedByExplicitList.Count + 1)
        foreach ($folder in $selectedByExplicitList) {
            $script:selectedFolders | Should -Contain $folder
        }
        $script:selectedFolders | Should -Contain (Join-Path $TestDrive 'compiler\old')
        $script:selectedFolders | Should -Not -Contain (Join-Path $TestDrive 'compiler\recent')
        Should -Invoke docker -Times 0 -ParameterFilter { $args[0] -eq 'container' -or $args[0] -eq 'rm' }
    }
}
