Describe 'Get-BCArtifactUrl Daily and Weekly with version' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../BcContainerHelper.psd1') -DisableNameChecking -Force

        function Get-ArtifactVersion([string] $url) {
            [System.Version]($url.Split('?')[0].Split('/')[4])
        }

        $script:country = 'w1'
        $script:latestVersion = Get-ArtifactVersion (Get-BCArtifactUrl -type Sandbox -country $country -select Latest)
        # A major that is not the latest one, to show that version is honoured
        $script:previousMajor = "$($latestVersion.Major - 1)"
    }

    It 'returns the <select> build of a given major that is not the latest major' -ForEach @(
        @{ select = 'Weekly' }
        @{ select = 'Daily' }
    ) {
        $url = Get-BCArtifactUrl -type Sandbox -country $country -version $previousMajor -select $select
        $url | Should -Not -BeNullOrEmpty
        $version = Get-ArtifactVersion $url
        $version.Major | Should -Be ([int]$previousMajor)
        $latestOfMajor = Get-ArtifactVersion (Get-BCArtifactUrl -type Sandbox -country $country -version $previousMajor -select Latest)
        $version | Should -BeLessOrEqual $latestOfMajor
    }

    It 'returns the same <select> build as without version when version is the latest major' -ForEach @(
        @{ select = 'Weekly' }
        @{ select = 'Daily' }
    ) {
        $withVersion = Get-BCArtifactUrl -type Sandbox -country $country -version "$($latestVersion.Major)" -select $select
        $withoutVersion = Get-BCArtifactUrl -type Sandbox -country $country -select $select
        $withVersion | Should -Be $withoutVersion
    }

    It 'accepts major.minor as version' {
        $majorMinor = "$($latestVersion.Major).$($latestVersion.Minor)"
        $url = Get-BCArtifactUrl -type Sandbox -country $country -version $majorMinor -select Weekly
        $version = Get-ArtifactVersion $url
        "$($version.Major).$($version.Minor)" | Should -Be $majorMinor
    }

    It 'still rejects before and after with <select>' -ForEach @(
        @{ select = 'Weekly' }
        @{ select = 'Daily' }
    ) {
        { Get-BCArtifactUrl -type Sandbox -country $country -select $select -before ([DateTime]::UtcNow) } | Should -Throw '*before or after*'
        { Get-BCArtifactUrl -type Sandbox -country $country -select $select -after ([DateTime]::UtcNow.AddDays(-30)) } | Should -Throw '*before or after*'
    }
}
