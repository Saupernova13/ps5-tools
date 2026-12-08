# Pester tests for the GTA VI save install commands. Offline, synthetic data only:
# never put real save files here.
# Run: Invoke-Pester -Path tests\PS5Gta6Save.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force

    # A synthetic console ASAV v1 file with a valid header checksum and tag.
    function New-FakeAsav {
        param([string]$Title, [int]$Seed = 1, [int]$CipherLength = 4096)
        InModuleScope PS5Tools -Parameters @{ Title = $Title; Seed = $Seed; CipherLength = $CipherLength } {
            param($Title, $Seed, $CipherLength)
            $stored = 0x170 + $CipherLength + 32
            $b = New-Object byte[] ($stored + 10)   # trailing junk past `stored` is ignored
            $rng = New-Object System.Random $Seed
            $cipher = New-Object byte[] $CipherLength
            $rng.NextBytes($cipher)
            [System.Array]::Copy([System.Text.Encoding]::ASCII.GetBytes('ASAV'), 0, $b, 0, 4)
            Set-PS5Gta6U32 $b 0x04 1
            Set-PS5Gta6U32 $b 0x10 0x180
            Set-PS5Gta6U32 $b 0x14 0x170
            Set-PS5Gta6U32 $b 0x18 380154
            Set-PS5Gta6U32 $b 0x1C 1278672
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint64]1796395918), 0, $b, 0x20, 8)
            $t = [System.Text.Encoding]::Unicode.GetBytes($Title)
            [System.Array]::Copy($t, 0, $b, 0x28, $t.Length)
            Set-PS5Gta6U32 $b 0x168 $stored
            [System.Array]::Copy($cipher, 0, $b, 0x170, $CipherLength)
            Set-PS5Gta6U32 $b 0x160 (Get-PS5Gta6AsavChecksum -Bytes $b)
            $bodyLength = $stored - 32
            [System.Array]::Copy((Get-PS5Gta6SaveTag -Bytes $b -Count $bodyLength), 0, $b, $bodyLength, 32)
            , $b
        }
    }

    function New-FakeExport {
        param([string]$Root, [string]$Title = 'Behind on Payments')
        $slot = Join-Path $Root 'sdimg_SAVEDATASARC0000'
        $null = New-Item -ItemType Directory -Path $slot -Force
        [System.IO.File]::WriteAllBytes((Join-Path $slot 'SARC0000'), (New-FakeAsav -Title $Title -Seed 1))
        $mem = Join-Path $Root 'sdimg_sce_sdmemory'
        $null = New-Item -ItemType Directory -Path $mem -Force
        [System.IO.File]::WriteAllBytes((Join-Path $mem 'memory.dat'), (New-FakeAsav -Title "(Autosave) $Title" -Seed 2))
    }
}

Describe 'GTA VI hashes' {
    It 'checksums a header the game wrote itself' {
        InModuleScope PS5Tools {
            $b = New-Object byte[] 0x128
            Set-PS5Gta6U32 $b 0 6
            Set-PS5Gta6U32 $b 4 380192
            Set-PS5Gta6U32 $b 8 ([Convert]::ToUInt32('dca3f469', 16))
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint64]1796395918), 0, $b, 0x10, 8)
            [System.Array]::Copy([byte[]]@(0x00, 0x89, 0xa4, 0x30), 0, $b, 0x18, 4)
            Set-PS5Gta6U32 $b 0x1C 380154
            Set-PS5Gta6U32 $b 0x20 1278672
            $t = [System.Text.Encoding]::Unicode.GetBytes('(Autosave) Behind on Payments')
            [System.Array]::Copy($t, 0, $b, 0x24, $t.Length)
            Get-PS5Gta6SlotHeaderChecksum -Header $b | Should -Be ([Convert]::ToUInt32('64503f03', 16))
        }
    }

    It 'resumes SHA-256 like HMAC-SHA256 for <len> bytes' -ForEach @(
        @{ len = 0 }, @{ len = 1 }, @{ len = 55 }, @{ len = 56 }, @{ len = 63 }, @{ len = 64 }, @{ len = 65 }, @{ len = 1000 }
    ) {
        InModuleScope PS5Tools -Parameters @{ len = $len } {
            param($len)
            $key = New-Object byte[] 64
            (New-Object System.Random 7).NextBytes($key)
            $ipad = [byte[]]($key | ForEach-Object { $_ -bxor 0x36 })
            $opad = [byte[]]($key | ForEach-Object { $_ -bxor 0x5c })
            $iv = [PS5Tools.Gta6Hash]::Iv
            $inner = [PS5Tools.Gta6Hash]::Sha256Compress($iv, $ipad, 0)
            $outer = [PS5Tools.Gta6Hash]::Sha256Compress($iv, $opad, 0)
            $data = New-Object byte[] $len
            (New-Object System.Random 9).NextBytes($data)
            $first = [PS5Tools.Gta6Hash]::Sha256Resume($inner, $data, 0, $len)
            $got = [PS5Tools.Gta6Hash]::Sha256Resume($outer, $first, 0, 32)
            $want = (New-Object System.Security.Cryptography.HMACSHA256 (, $key)).ComputeHash($data)
            [System.BitConverter]::ToString($got) | Should -Be ([System.BitConverter]::ToString($want))
        }
    }

    It 'names containers with FNV-1a 64' {
        InModuleScope PS5Tools {
            Get-PS5Gta6ContainerName -Name 'SARC0000' | Should -Be 'SARC0000~f3a9b4e1a0576c96'
            Get-PS5Gta6ContainerName -Name 'Player' | Should -Be 'Player~333dc56ddffd8ea0'
            Get-PS5Gta6ContainerName -Name 'SettingsProfileSettings' | Should -Be 'SettingsProfileSettings~0b4e25fca06268d0'
        }
    }
}

Describe 'ASAV conversion' {
    It 'validates, converts to v2 keeping the ciphertext, and rejects a tampered file' {
        $raw = New-FakeAsav -Title 'Behind on Payments'
        InModuleScope PS5Tools -Parameters @{ raw = $raw } {
            param($raw)
            Test-PS5Gta6AsavFile -Bytes $raw | Should -BeTrue
            $v2 = ConvertTo-PS5Gta6V2Save -Bytes $raw
            (Get-PS5Gta6AsavHeader -Bytes $v2).Version | Should -Be 2
            $v2.Length | Should -Be (0x170 + 4096 + 32)
            Test-PS5Gta6AsavFile -Bytes $v2 | Should -BeTrue
            [System.Convert]::ToBase64String($v2, 0x170, 4096) | Should -Be ([System.Convert]::ToBase64String($raw, 0x170, 4096))
            $bad = [byte[]]$raw.Clone()
            $bad[0x200] = $bad[0x200] -bxor 1
            Test-PS5Gta6AsavFile -Bytes $bad | Should -BeFalse
        }
    }
}

Describe 'Slot header' {
    It 'validates, and fails on a changed title or a different save' {
        $a = New-FakeAsav -Title 'Behind on Payments' -Seed 1
        $b = New-FakeAsav -Title 'Behind on Payments' -Seed 5
        InModuleScope PS5Tools -Parameters @{ a = $a; b = $b } {
            param($a, $b)
            $save = ConvertTo-PS5Gta6V2Save -Bytes $a
            $other = ConvertTo-PS5Gta6V2Save -Bytes $b
            $hdr = New-PS5Gta6SlotHeader -Save $save -Colour ([byte[]]@(1, 2, 3, 4))
            $hdr.Length | Should -Be 296
            Test-PS5Gta6SlotHeader -Header $hdr -Save $save | Should -BeTrue
            $tampered = [byte[]]$hdr.Clone()
            $tampered[0x24] = $tampered[0x24] -bxor 1
            Test-PS5Gta6SlotHeader -Header $tampered -Save $save | Should -BeFalse
            Test-PS5Gta6SlotHeader -Header $hdr -Save $other | Should -BeFalse
        }
    }
}

Describe 'Install-PS5Gta6Save' {
    BeforeEach {
        $script:export = Join-Path $TestDrive ('export' + [guid]::NewGuid().ToString('N'))
        $script:saves = Join-Path $TestDrive ('saves' + [guid]::NewGuid().ToString('N'))
        New-FakeExport -Root $script:export
    }

    It 'installs SARC0000 and SARC0015 with manifests and leaves other containers alone' {
        $player = Join-Path $script:saves 'Player~333dc56ddffd8ea0\v3'
        $null = New-Item -ItemType Directory -Path $player -Force
        [System.IO.File]::WriteAllBytes((Join-Path $player '0'), [byte[]](1, 2, 3))
        $rows = @(Install-PS5Gta6Save -Path $script:export -Destination $script:saves)
        $rows.Count | Should -Be 2
        ($rows | ForEach-Object Status | Sort-Object -Unique) | Should -Be 'New'
        $folder = Get-ChildItem -LiteralPath $script:saves -Directory | Where-Object Name -like 'SARC0015~*'
        $folder | Should -Not -BeNullOrEmpty
        $manifest = [System.IO.File]::ReadAllBytes((Join-Path $folder.FullName 'v1\manifest'))
        $expected = [byte[]]@(8, 0, 0, 0) + [System.Text.Encoding]::ASCII.GetBytes('SARC0015') +
            [byte[]]@(8, 0, 0, 0) + [System.Text.Encoding]::ASCII.GetBytes('SARC0015') +
            [byte[]]@(14, 0, 0, 0) + [System.Text.Encoding]::ASCII.GetBytes('Save Game Data') +
            [byte[]]@(16, 0, 0, 0) + [System.Text.Encoding]::ASCII.GetBytes('Save Game Header')
        [System.BitConverter]::ToString($manifest) | Should -Be ([System.BitConverter]::ToString($expected))
        Test-Path -LiteralPath (Join-Path $script:saves 'SARC0000~f3a9b4e1a0576c96\v1\0') | Should -BeTrue
        [System.IO.File]::ReadAllBytes((Join-Path $player '0')).Length | Should -Be 3
    }

    It 'carries the colour over from an existing header with the same mission title' {
        $first = @(Install-PS5Gta6Save -Path $script:export -Destination $script:saves)
        $hdrPath = Join-Path $script:saves 'SARC0000~f3a9b4e1a0576c96\v1\1'
        $h = [System.IO.File]::ReadAllBytes($hdrPath)
        $h[0x18] = 9; $h[0x19] = 8; $h[0x1A] = 7; $h[0x1B] = 6
        [System.IO.File]::WriteAllBytes($hdrPath, $h)
        $null = Install-PS5Gta6Save -Path $script:export -Destination $script:saves
        $new = [System.IO.File]::ReadAllBytes($hdrPath)
        $new[0x18..0x1B] | Should -Be @(9, 8, 7, 6)
        # the autosave shares the mission title, so it takes the same colour
        $auto = Get-ChildItem -LiteralPath $script:saves -Directory | Where-Object Name -like 'SARC0015~*'
        $a = [System.IO.File]::ReadAllBytes((Join-Path $auto.FullName 'v1\1'))
        $a[0x18..0x1B] | Should -Be @(9, 8, 7, 6)
    }

    It 'writes nothing with -WhatIf' {
        $rows = @(Install-PS5Gta6Save -Path $script:export -Destination $script:saves -WhatIf)
        $rows.Count | Should -Be 2
        Test-Path -LiteralPath $script:saves | Should -BeFalse
    }

    It 'reports Unchanged on a second run and backs up the existing containers' {
        $null = Install-PS5Gta6Save -Path $script:export -Destination $script:saves
        $rows = @(Install-PS5Gta6Save -Path $script:export -Destination $script:saves)
        ($rows | ForEach-Object Status | Sort-Object -Unique) | Should -Be 'Unchanged'
        @(Get-ChildItem -LiteralPath $script:export -Filter 'PC saves before import *.zip').Count | Should -BeGreaterThan 0
    }

    It 'throws on a corrupt input and writes nothing' {
        $file = Join-Path $script:export 'sdimg_sce_sdmemory\memory.dat'
        $b = [System.IO.File]::ReadAllBytes($file)
        $b[0x300] = $b[0x300] -bxor 1
        [System.IO.File]::WriteAllBytes($file, $b)
        { Install-PS5Gta6Save -Path $script:export -Destination $script:saves } | Should -Throw '*SARC0015*fails its own checks*'
        Test-Path -LiteralPath $script:saves | Should -BeFalse
    }
}

Describe 'Test-PS5Gta6Save' {
    It 'lists installed slots and flags a broken header checksum' {
        $export = Join-Path $TestDrive ('export' + [guid]::NewGuid().ToString('N'))
        $saves = Join-Path $TestDrive ('saves' + [guid]::NewGuid().ToString('N'))
        New-FakeExport -Root $export
        $null = Install-PS5Gta6Save -Path $export -Destination $saves
        @(Test-PS5Gta6Save -Path $saves | Where-Object { -not $_.Listed }).Count | Should -Be 0
        @(Test-PS5Gta6Save -Path $saves).Count | Should -Be 2
        $hdrPath = Join-Path $saves 'SARC0000~f3a9b4e1a0576c96\v1\1'
        $h = [System.IO.File]::ReadAllBytes($hdrPath)
        $h[0x0C] = $h[0x0C] -bxor 1
        [System.IO.File]::WriteAllBytes($hdrPath, $h)
        $rows = @(Test-PS5Gta6Save -Path $saves)
        ($rows | Where-Object Container -like 'SARC0000~*').Listed | Should -BeFalse
        ($rows | Where-Object Container -like 'SARC0015~*').Listed | Should -BeTrue
    }
}
