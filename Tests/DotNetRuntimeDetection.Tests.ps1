BeforeAll {
    $source = Join-Path $PSScriptRoot '..\InitializeModule.ps1'
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$parseErrors)
    if ($parseErrors) { throw ($parseErrors | Out-String) }
    # Run only runtime detection, without initializing the module or accessing host runtimes.
    $statement = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Clauses[0].Item1.Extent.Text -eq '$isWindows' -and
        $node.Extent.Text -match '\$netCoreAppFolder'
    }, $true)
    if (!$statement) { throw 'Installed .NET runtime detection block was not found.' }
    $detectRuntime = [scriptblock]::Create($statement.Extent.Text)
    if ($PSVersionTable.PSEdition -eq 'Desktop') { $isWindows = $true }
}

Describe 'Installed .NET runtime detection' {
    It '<scenario>' -ForEach @(
        @{
            scenario = 'selects .NET 10 when .NET 8 is absent'
            netCore = @('10.0.1'); aspNetCore = @('10.0.1'); expected = [version]'10.0.1'
        }
        @{
            scenario = 'keeps .NET 9 excluded even when it is the only complete pair'
            netCore = @('9.0.1'); aspNetCore = @('9.0.1'); expected = $null
        }
        @{
            scenario = 'retains .NET 8 when .NET 10 is incomplete and .NET 9 is excluded'
            netCore = @('8.0.1', '9.0.1', '10.0.1'); aspNetCore = @('8.0.1', '9.0.1'); expected = [version]'8.0.1'
        }
        @{
            scenario = 'selects the highest complete .NET 10 pair below an unpaired patch'
            netCore = @('10.0.1', '10.0.9', '10.0.10'); aspNetCore = @('10.0.1', '10.0.9'); expected = [version]'10.0.9'
        }
    ) {
        $dotNetRuntimeVersionInstalled = [version]'0.0.0'
        Mock Test-Path { $true } -ParameterFilter {
            $Path -eq 'C:\Program Files\dotnet\shared' -or
            $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App'
        }
        Mock Test-Path { $aspNetCore -contains (Split-Path $Path -Leaf) } -ParameterFilter {
            $Path -like 'C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App\*'
        }
        Mock Get-ChildItem {
            $netCore | ForEach-Object { [pscustomobject]@{ Name = $_ } }
        } -ParameterFilter { $Path -eq 'C:\Program Files\dotnet\shared\Microsoft.NETCore.App' }

        . $detectRuntime

        $dotNetRuntimeVersionInstalled | Should -Be $expected
    }
}
