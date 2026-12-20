BeforeAll {
    $sourceFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'AL-Go\New-ALGoRepo.ps1'
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($sourceFile, [ref]$null, [ref]$parseErrors)
    if ($parseErrors) {
        throw ($parseErrors | Out-String)
    }
    $function = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq 'New-ALGoRepo'
    }, $false)

    # Execute only the shipped ID lists, dependency classification and folder routing.
    # Repository creation, Azure setup and the fallback AL source scan must not run.
    $initialization = foreach ($statement in $function.Body.EndBlock.Statements) {
        if ($statement -isnot [System.Management.Automation.Language.AssignmentStatementAst]) {
            break
        }
        $statement.Extent.Text
    }
    $script:initializeAppIds = [scriptblock]::Create($initialization -join "`n")
    $blocks = foreach ($condition in @(
        '$appJson.PSObject.Properties.Name -eq "dependencies"'
        '$ttype -eq "Test App"'
    )) {
        $matches = @($function.Body.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.IfStatementAst] -and
            $node.Clauses[0].Item1.Extent.Text -eq $condition
        }, $true))
        if ($matches.Count -ne 1) {
            throw "Expected one classification block for $condition"
        }
        $matches[0].Extent.Text
    }
    $script:classifyAndRoute = [scriptblock]::Create($blocks -join "`n")
}

Describe 'New-ALGoRepo dependency classification' {
    It 'routes <name> to the correct project folder list' -TestCases @(
        @{ name = 'Application Test Library using id'; property = 'id'; id = 'd852d5d2-a39d-4179-baeb-f99a19e32510'; isTest = $true }
        @{ name = 'Application Test Library using AppId'; property = 'AppId'; id = 'd852d5d2-a39d-4179-baeb-f99a19e32510'; isTest = $true }
        @{ name = 'a regular application dependency'; property = 'id'; id = 'c1335042-3002-4257-bf8a-75c898ccb1b8'; isTest = $false }
    ) {
        param($property, $id, $isTest)
        . $initializeAppIds
        $appJson = [pscustomobject]@{ dependencies = @([pscustomobject]@{ $property = $id }) }
        $ttype = 'PTE'
        $folderName = 'Sample App'
        $projectSettings = [pscustomobject]@{ AppFolders = @(); TestFolders = @() }

        . $classifyAndRoute

        ($ttype -eq 'Test App') | Should -Be $isTest
        ($projectSettings.TestFolders -contains $folderName) | Should -Be $isTest
        ($projectSettings.AppFolders -contains $folderName) | Should -Be (-not $isTest)
    }
}
