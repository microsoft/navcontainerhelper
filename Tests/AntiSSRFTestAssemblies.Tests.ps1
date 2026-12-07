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

    # The DLL copy loop used by Run-TestsInBcContainer -connectFromHost.
    $copyAntiSSRF = [scriptblock]::Create((Get-SourceStatement -path '..\AppHandling\Run-TestsInNavContainer.ps1' -predicate {
        param($node)
        $node -is [System.Management.Automation.Language.ForEachStatementAst] -and $node.Variable.VariablePath.UserPath -eq 'antiSSRFdllName'
    }))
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

    It 'copies <name> to the host folder' -ForEach @(
        @{ name = 'Microsoft.Security.AntiSSRF.dll'; expected = @('Microsoft.Security.AntiSSRF.dll') }
        @{ name = 'Microsoft.Internal.AntiSSRF.dll'; expected = @('Microsoft.Internal.AntiSSRF.dll') }
    ) {
        $expected | ForEach-Object { Set-Content -Path (Join-Path $sourceFolder $_) -Value '' }

        . $copyAntiSSRF

        @(Get-ChildItem -Path $hostFolder -Name) | Should -Be $expected
    }

    It 'loads the public AntiSSRF DLL without System.Threading.Tasks.Extensions.dll' {
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Security.AntiSSRF.dll') -Value ''
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Internal.AntiSSRF.dll') -Value ''
        $script:loaded = @()
        function Add-Type { Param([string] $Path) $script:loaded += $Path }

        . $loadAntiSSRF

        $script:loaded | Should -Be @(Join-Path $sourceFolder 'Microsoft.Security.AntiSSRF.dll')
    }

    It 'loads the internal AntiSSRF DLL with System.Threading.Tasks.Extensions.dll' {
        Set-Content -Path (Join-Path $sourceFolder 'Microsoft.Internal.AntiSSRF.dll') -Value ''
        $script:loaded = @()
        function Add-Type { Param([string] $Path) $script:loaded += $Path }

        { . $loadAntiSSRF } | Should -Throw '*System.Threading.Tasks.Extensions.dll*'
        $script:loaded | Should -BeNullOrEmpty
    }
}
