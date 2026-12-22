# Pester tests for the shared port probe and the boot watchers built on it. No
# console and no waiting: ports and sleeps are mocked.
# Run: Invoke-Pester -Path tests\PS5Watchers.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Boot watchers' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    BeforeEach {
        # Mock bodies run in the module scope, so shared state lives in a global.
        # Down: probe numbers (1, 2, ...) that find the port closed.
        $global:PortTest = @{ Calls = 0; Down = { $false } }
        Mock Start-Sleep -ModuleName PS5Tools { }
        Mock Write-Host -ModuleName PS5Tools { }
        Mock Test-PS5Port -ModuleName PS5Tools {
            $global:PortTest.Calls++
            return -not (& $global:PortTest.Down $global:PortTest.Calls)
        }
        Mock Invoke-PS5LoadPayloadByName -ModuleName PS5Tools { 'OK' }
    }
    AfterAll { Remove-Variable -Name PortTest -Scope Global -ErrorAction SilentlyContinue }

    It 'Find-PS5AnsweringHost returns the first target that answers, or nothing' {
        $global:PortTest.Down = { param($n) $n -eq 1 }
        InModuleScope PS5Tools { Find-PS5AnsweringHost -Targets 'lan', 'tailnet' -Port 1 } | Should -Be 'tailnet'
        $global:PortTest.Down = { $true }
        InModuleScope PS5Tools { Find-PS5AnsweringHost -Targets 'lan', 'tailnet' -Port 1 } | Should -BeNullOrEmpty
    }

    It 'Watch-PS5Boot: the old session ends, the new one stays up: STABLE' {
        $global:PortTest.Down = { param($n) $n -eq 2 }
        (Watch-PS5Boot -ComputerName console -StableSeconds 0).Verdict | Should -Be 'STABLE'
    }
    It 'Watch-PS5Boot: the new session dies: CRASHED' {
        $global:PortTest.Down = { param($n) $n -ne 2 }
        (Watch-PS5Boot -ComputerName console -StableSeconds 600).Verdict | Should -Be 'CRASHED'
    }
    It 'Watch-PS5Boot: the console never powers off: TIMEOUT in phase 0' {
        $verdict = Watch-PS5Boot -ComputerName console -TimeoutMinutes 0
        $verdict.Verdict | Should -Be 'TIMEOUT'
        $verdict.Phase | Should -Be 0
    }

    It 'Invoke-PS5LateLoad: the chain survives the payload: STABLE' {
        $verdict = Invoke-PS5LateLoad -Payload local/x -ComputerName console -MeasureSeconds 0
        $verdict.Verdict | Should -Be 'STABLE'
        $verdict.Target | Should -Be 'console'
        Should -Invoke Invoke-PS5LoadPayloadByName -ModuleName PS5Tools -Times 1 -Exactly -ParameterFilter { $ComputerName -eq 'console' -and $PayloadName -eq 'local/x' }
    }
    It 'Invoke-PS5LateLoad: pldmgr stays down after the payload: CRASHED' {
        $global:PortTest.Down = { param($n) $n -gt 3 }
        (Invoke-PS5LateLoad -Payload local/x -ComputerName console -MeasureSeconds 600).Verdict | Should -Be 'CRASHED'
    }
    It 'Invoke-PS5LateLoad: the chain dies while settling: CHAIN-DOWN, nothing loaded' {
        $global:PortTest.Down = { param($n) $n -gt 1 }
        (Invoke-PS5LateLoad -Payload local/x -ComputerName console).Verdict | Should -Be 'CHAIN-DOWN'
        Should -Invoke Invoke-PS5LoadPayloadByName -ModuleName PS5Tools -Times 0 -Exactly
    }
}
