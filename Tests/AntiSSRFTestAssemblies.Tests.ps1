BeforeAll {
    function Get-SourceStatement {
        Param(
            [string] $path,
            [scriptblock] $predicate
        )
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $path), [ref]$null, [ref]$null)
        $statement = $ast.Find($predicate, $true)
        if (!$statement) { throw "Statement not found in $path" }
        return $statement.Extent.Text
    }

    # The AntiSSRF loading statements from PsTestFunctions.ps1 (path variables and the if/elseif load block).
    $psTestFunctionsAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\AppHandling\PsTestFunctions.ps1'), [ref]$null, [ref]$null)
    $loadStatements = @($psTestFunctionsAst.EndBlock.Statements | Where-Object {
        $_.Extent.Text -match 'AntiSSRFdll' -and $_.Extent.Text -notmatch '^\s*function'
    })
    if ($loadStatements.Count -ne 3) { throw "Expected 3 AntiSSRF load statements in PsTestFunctions.ps1, found $($loadStatements.Count)" }
    $loadAntiSSRF = [scriptblock]::Create(($loadStatements.Extent.Text -join "`n"))

    # The DLL copy loops used by Run-TestsInBcContainer and Run-ConnectionTestToBcContainer -connectFromHost.
    $copyLoopPredicate = {
        param($node)
        $node -is [System.Management.Automation.Language.ForEachStatementAst] -and $node.Variable.VariablePath.UserPath -eq 'antiSSRFdllName'
    }
    $copyAntiSSRFScripts = @{
        'Run-TestsInNavContainer.ps1' = [scriptblock]::Create((Get-SourceStatement -path '..\AppHandling\Run-TestsInNavContainer.ps1' -predicate $copyLoopPredicate))
        'Run-ConnectionTestToNavContainer.ps1' = [scriptblock]::Create((Get-SourceStatement -path '..\AppHandling\Run-ConnectionTestToNavContainer.ps1' -predicate $copyLoopPredicate))
    }
}

Describe 'AntiSSRF assemblies for host-connected test runs' {
    BeforeEach {
        $sourceFolder = Join-Path $TestDrive 'source'
        $hostFolder = Join-Path $TestDrive 'host'
        New-Item -ItemType Directory -Path $sourceFolder, $hostFolder -Force | Out-Null
        Get-ChildItem -Path $sourceFolder, $hostFolder -File | Remove-Item -Force
        $clientDllPath = Join-Path $sourceFolder 'Microsoft.Dynamics.Framework.UI.Client.dll'
        $myClientDllPath = Join-Path $hostFolder 'Microsoft.Dynamics.Framework.UI.Client.dll'
    }

    It '<script> copies <name> to the host folder' -ForEach @(
        @{ script = 'Run-TestsInNavContainer.ps1'; name = 'Microsoft.Security.AntiSSRF.dll' }
        @{ script = 'Run-TestsInNavContainer.ps1'; name = 'Microsoft.Internal.AntiSSRF.dll' }
        @{ script = 'Run-ConnectionTestToNavContainer.ps1'; name = 'Microsoft.Security.AntiSSRF.dll' }
        @{ script = 'Run-ConnectionTestToNavContainer.ps1'; name = 'Microsoft.Internal.AntiSSRF.dll' }
    ) {
        Set-Content -Path (Join-Path $sourceFolder $name) -Value ''

        . $copyAntiSSRFScripts[$script]

        @(Get-ChildItem -Path $hostFolder -Name) | Should -Be @($name)
    }

    It '<script> adds the AntiSSRF DLL when the client DLL is already cached' -ForEach @(
        @{ script = 'Run-TestsInNavContainer.ps1' }
        @{ script = 'Run-ConnectionTestToNavContainer.ps1' }
    ) {
        Set-Content -Path $clientDllPath -Value 'client'
        Set-Content -Path $myClientDllPath -Value 'client'
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Security.AntiSSRF.dll') -Value ''

        . $copyAntiSSRFScripts[$script]

        Join-Path $hostFolder 'Microsoft.Security.AntiSSRF.dll' | Should -Exist
    }

    It 'loads the public AntiSSRF DLL without System.Threading.Tasks.Extensions.dll' {
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Security.AntiSSRF.dll') -Value ''
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Internal.AntiSSRF.dll') -Value ''
        $script:loaded = @()
        function Add-Type { Param([string] $Path) $script:loaded += $Path }

        . $loadAntiSSRF

        $script:loaded | Should -Be @(Join-Path $sourceFolder 'Microsoft.Security.AntiSSRF.dll')
    }

    It 'fails to load the internal AntiSSRF DLL when System.Threading.Tasks.Extensions.dll is missing' {
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Internal.AntiSSRF.dll') -Value ''
        $script:loaded = @()
        function Add-Type { Param([string] $Path) $script:loaded += $Path }

        { . $loadAntiSSRF } | Should -Throw '*System.Threading.Tasks.Extensions.dll*'
        $script:loaded | Should -BeNullOrEmpty
    }
}
