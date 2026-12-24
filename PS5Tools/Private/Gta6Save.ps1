# GTA VI save conversion: PS5 export -> the PC runners' (CNF-Larp, Victory, darner) save tree.
# Format notes live in %USERPROFILE%\.ecosystem\ps5\gta-6-save-format.md. The ASAV integrity-tag midstates and
# the ASAV header seed come from gta6_save_tool.py in github.com/Noamb15/gta6-ps5-to-victory;
# the slot-header hash was read from game_scarlett_master.exe 1.0.2.1.
#
# The byte loops live in inline C# (built into Windows PowerShell, nothing to install): PowerShell
# loops are too slow for ~430 KB saves and 5.1 uint64 multiplication overflows. C# 5 only.

if (-not ('PS5Tools.Gta6Hash' -as [type])) {
    Add-Type -TypeDefinition @'
namespace PS5Tools
{
    public static class Gta6Hash
    {
        public const uint AsavSeed = 0x4BF672EDu;
        public static readonly uint[] Iv = new uint[] {
            0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au, 0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u };
        public static readonly uint[] Inner = new uint[] {
            0x4710EAAAu, 0x037CCC2Cu, 0x6F0951E4u, 0xF47E5CABu, 0x4336B48Au, 0xD406CCBDu, 0xFFB06142u, 0x3AB12B69u };
        public static readonly uint[] Outer = new uint[] {
            0x249F1D72u, 0x38AF7FB4u, 0xFB751A8Bu, 0x18CC9974u, 0x1983CA88u, 0x9600194Au, 0x1F423665u, 0x81B17751u };

        static readonly uint[] K = new uint[] {
            0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
            0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
            0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
            0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
            0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
            0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
            0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
            0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u };

        // One-at-a-time over SIGNED bytes, finalised on every call (the game's hash).
        public static uint Oaat(byte[] data, int offset, int count, uint seed)
        {
            unchecked
            {
                uint h = seed;
                for (int i = offset; i < offset + count; i++)
                {
                    h += (uint)(int)(sbyte)data[i];
                    h += h << 10;
                    h ^= h >> 6;
                }
                h *= 9;
                h ^= h >> 11;
                h += h << 15;
                return h;
            }
        }

        public static ulong Fnv1a64(string s)
        {
            unchecked
            {
                ulong h = 0xcbf29ce484222325UL;
                byte[] b = System.Text.Encoding.ASCII.GetBytes(s);
                for (int i = 0; i < b.Length; i++)
                {
                    h ^= b[i];
                    h *= 0x100000001b3UL;
                }
                return h;
            }
        }

        static uint Rotr(uint x, int n) { return (x >> n) | (x << (32 - n)); }

        public static uint[] Sha256Compress(uint[] state, byte[] block, int offset)
        {
            unchecked
            {
                uint[] w = new uint[64];
                for (int i = 0; i < 16; i++)
                {
                    int p = offset + i * 4;
                    w[i] = ((uint)block[p] << 24) | ((uint)block[p + 1] << 16) | ((uint)block[p + 2] << 8) | block[p + 3];
                }
                for (int i = 16; i < 64; i++)
                {
                    uint s0 = Rotr(w[i - 15], 7) ^ Rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
                    uint s1 = Rotr(w[i - 2], 17) ^ Rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
                    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
                }
                uint a = state[0], b = state[1], c = state[2], d = state[3];
                uint e = state[4], f = state[5], g = state[6], h = state[7];
                for (int i = 0; i < 64; i++)
                {
                    uint t1 = h + (Rotr(e, 6) ^ Rotr(e, 11) ^ Rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i];
                    uint t2 = (Rotr(a, 2) ^ Rotr(a, 13) ^ Rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
                    h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
                }
                return new uint[] { state[0] + a, state[1] + b, state[2] + c, state[3] + d,
                                    state[4] + e, state[5] + f, state[6] + g, state[7] + h };
            }
        }

        // SHA-256 continued from a midstate that already absorbed one 64-byte block.
        public static byte[] Sha256Resume(uint[] state, byte[] data, int offset, int count)
        {
            long total = 64L + count;
            int padded = ((count + 1 + 8 + 63) / 64) * 64;
            byte[] m = new byte[padded];
            System.Array.Copy(data, offset, m, 0, count);
            m[count] = 0x80;
            ulong bits = (ulong)total * 8UL;
            for (int i = 0; i < 8; i++) m[padded - 1 - i] = (byte)(bits >> (8 * i));
            uint[] s = (uint[])state.Clone();
            for (int p = 0; p < padded; p += 64) s = Sha256Compress(s, m, p);
            byte[] r = new byte[32];
            for (int i = 0; i < 8; i++)
            {
                r[i * 4] = (byte)(s[i] >> 24); r[i * 4 + 1] = (byte)(s[i] >> 16);
                r[i * 4 + 2] = (byte)(s[i] >> 8); r[i * 4 + 3] = (byte)s[i];
            }
            return r;
        }
    }
}
'@
}

$script:Gta6AsavHeaderSize = 0x170
$script:Gta6TagSize = 32
$script:Gta6SlotHeaderSize = 0x128

function Get-PS5Gta6U32 {
    param([byte[]]$Bytes, [int]$Offset)
    [System.BitConverter]::ToUInt32($Bytes, $Offset)
}

function Set-PS5Gta6U32 {
    param([byte[]]$Bytes, [int]$Offset, [uint32]$Value)
    [System.Array]::Copy([System.BitConverter]::GetBytes($Value), 0, $Bytes, $Offset, 4)
}

function Get-PS5Gta6AsavChecksum {
    # OAAT over the 0x170 header with its own checksum field (0x160..0x163) zeroed.
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    $h = New-Object byte[] $script:Gta6AsavHeaderSize
    [System.Array]::Copy($Bytes, 0, $h, 0, $script:Gta6AsavHeaderSize)
    [System.Array]::Clear($h, 0x160, 4)
    [PS5Tools.Gta6Hash]::Oaat($h, 0, $h.Length, [PS5Tools.Gta6Hash]::AsavSeed)
}

function Get-PS5Gta6SaveTag {
    # HMAC-SHA256 with the key already absorbed into the INNER/OUTER midstates.
    param([Parameter(Mandatory = $true)][byte[]]$Bytes, [Parameter(Mandatory = $true)][int]$Count)
    $inner = [PS5Tools.Gta6Hash]::Sha256Resume([PS5Tools.Gta6Hash]::Inner, $Bytes, 0, $Count)
    [PS5Tools.Gta6Hash]::Sha256Resume([PS5Tools.Gta6Hash]::Outer, $inner, 0, $inner.Length)
}

function Get-PS5Gta6AsavHeader {
    # Reads the ASAV header fields; throws when the bytes are not an ASAV header at all.
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    if ($Bytes.Length -lt $script:Gta6AsavHeaderSize -or
        [System.Text.Encoding]::ASCII.GetString($Bytes, 0, 4) -ne 'ASAV') {
        throw 'Not a GTA VI ASAV save file (missing the ASAV header).'
    }
    $title = [System.Text.Encoding]::Unicode.GetString($Bytes, 0x28, 0x100).Split([char]0)[0]
    [pscustomobject][ordered]@{
        Version    = Get-PS5Gta6U32 $Bytes 0x04
        Flags      = Get-PS5Gta6U32 $Bytes 0x10
        HeaderSize = Get-PS5Gta6U32 $Bytes 0x14
        Clear      = Get-PS5Gta6U32 $Bytes 0x18
        Decoded    = Get-PS5Gta6U32 $Bytes 0x1C
        Timestamp  = [System.BitConverter]::ToUInt64($Bytes, 0x20)
        Title      = $title
        Checksum   = Get-PS5Gta6U32 $Bytes 0x160
        Stored     = Get-PS5Gta6U32 $Bytes 0x168
    }
}

function Test-PS5Gta6AsavFile {
    # Magic, header size, header checksum and integrity tag all have to match.
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    try { $hd = Get-PS5Gta6AsavHeader -Bytes $Bytes } catch { return $false }
    $minimum = $script:Gta6AsavHeaderSize + $script:Gta6TagSize
    if ($hd.HeaderSize -ne $script:Gta6AsavHeaderSize -or $hd.Stored -lt $minimum -or $hd.Stored -gt $Bytes.Length) {
        return $false
    }
    if ($hd.Checksum -ne (Get-PS5Gta6AsavChecksum -Bytes $Bytes)) { return $false }
    $bodyLength = [int]$hd.Stored - $script:Gta6TagSize
    $tag = Get-PS5Gta6SaveTag -Bytes $Bytes -Count $bodyLength
    for ($i = 0; $i -lt 32; $i++) {
        if ($tag[$i] -ne $Bytes[$bodyLength + $i]) { return $false }
    }
    $true
}

function ConvertTo-PS5Gta6Save {
    # Sets the ASAV version, header checksum and tag; the ciphertext is never touched.
    # Output is exactly `Stored` bytes (trailing junk dropped).
    param([Parameter(Mandatory = $true)][byte[]]$Bytes, [Parameter(Mandatory = $true)][uint32]$Version)
    $hd = Get-PS5Gta6AsavHeader -Bytes $Bytes
    $bodyLength = [int]$hd.Stored - $script:Gta6TagSize
    $out = New-Object byte[] $hd.Stored
    [System.Array]::Copy($Bytes, 0, $out, 0, $bodyLength)
    Set-PS5Gta6U32 $out 0x04 $Version
    Set-PS5Gta6U32 $out 0x160 (Get-PS5Gta6AsavChecksum -Bytes $out)
    [System.Array]::Copy((Get-PS5Gta6SaveTag -Bytes $out -Count $bodyLength), 0, $out, $bodyLength, $script:Gta6TagSize)
    , $out
}

function ConvertTo-PS5Gta6V2Save {
    # Console ASAV v1 -> PC v2.
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    ConvertTo-PS5Gta6Save -Bytes $Bytes -Version 2
}

function ConvertTo-PS5Gta6V1Save {
    # PC ASAV v2 -> console v1.
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    ConvertTo-PS5Gta6Save -Bytes $Bytes -Version 1
}

function Get-PS5Gta6ConsoleTarget {
    # PC slot name -> the console save image and file inside it; $null for slots that never go to the console.
    # The autosave file (memory.dat) is fixed-size: callers pad to the console's current size.
    param([Parameter(Mandatory = $true)][string]$Name)
    if ($Name -eq 'SARC0015') {
        return [pscustomobject]@{ Save = 'sdimg_sce_sdmemory'; File = 'memory.dat'; FixedSize = $true }
    }
    if ($Name -match '^SARC(00(0\d|1[0-4]))$') {
        return [pscustomobject]@{ Save = "sdimg_SAVEDATA$Name"; File = $Name; FixedSize = $false }
    }
}

function Get-PS5Gta6ConsoleBuffer {
    # The exact bytes of the console file: the v1 save, zero-padded to the fixed size when the file has one.
    param([Parameter(Mandatory = $true)][byte[]]$Save, [int64]$FixedSize = 0)
    if ($FixedSize -le 0) { return , $Save }
    if ($Save.Length -gt $FixedSize) {
        throw "The save is $($Save.Length) bytes but the console file is fixed at $FixedSize; refusing to write."
    }
    $buf = New-Object byte[] $FixedSize
    [System.Array]::Copy($Save, 0, $buf, 0, $Save.Length)
    , $buf
}

function Get-PS5Gta6SlotHeaderChecksum {
    # time, title, colour, clear, decoded, data hash; each call seeded by the last.
    param([Parameter(Mandatory = $true)][byte[]]$Header)
    $h = [PS5Tools.Gta6Hash]::Oaat($Header, 0x10, 8, 0)
    foreach ($part in @(@(0x24, 0x100), @(0x18, 4), @(0x1C, 4), @(0x20, 4), @(0x08, 4))) {
        $h = [PS5Tools.Gta6Hash]::Oaat($Header, $part[0], $part[1], $h)
    }
    $h
}

function New-PS5Gta6SlotHeader {
    # The 296-byte Save Game Header the game writes; a wrong checksum hides the slot with no error.
    param(
        [Parameter(Mandatory = $true)][byte[]]$Save,
        [Parameter(Mandatory = $true)][byte[]]$Colour
    )
    $hd = Get-PS5Gta6AsavHeader -Bytes $Save
    $b = New-Object byte[] $script:Gta6SlotHeaderSize
    Set-PS5Gta6U32 $b 0 6
    Set-PS5Gta6U32 $b 4 $Save.Length
    Set-PS5Gta6U32 $b 8 ([PS5Tools.Gta6Hash]::Oaat($Save, 0, $Save.Length, 0))
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint64]$hd.Timestamp), 0, $b, 0x10, 8)
    [System.Array]::Copy($Colour, 0, $b, 0x18, 4)
    Set-PS5Gta6U32 $b 0x1C $hd.Clear
    Set-PS5Gta6U32 $b 0x20 $hd.Decoded
    $title = [System.Text.Encoding]::Unicode.GetBytes($hd.Title)
    [System.Array]::Copy($title, 0, $b, 0x24, [Math]::Min($title.Length, 0x100 - 2))
    Set-PS5Gta6U32 $b 0x0C (Get-PS5Gta6SlotHeaderChecksum -Header $b)
    , $b
}

function Test-PS5Gta6SlotHeader {
    # What the game's parser checks (size, version 6, checksum) plus the +8 hash of the save file.
    param([Parameter(Mandatory = $true)][byte[]]$Header, [Parameter(Mandatory = $true)][byte[]]$Save)
    $Header.Length -eq $script:Gta6SlotHeaderSize -and
        (Get-PS5Gta6U32 $Header 0) -eq 6 -and
        (Get-PS5Gta6U32 $Header 0x0C) -eq (Get-PS5Gta6SlotHeaderChecksum -Header $Header) -and
        (Get-PS5Gta6U32 $Header 8) -eq [PS5Tools.Gta6Hash]::Oaat($Save, 0, $Save.Length, 0)
}

function Get-PS5Gta6SlotHeaderTitle {
    param([Parameter(Mandatory = $true)][byte[]]$Header)
    $n = [Math]::Min(0x100, $Header.Length - 0x24)
    if ($n -le 0) { return '' }
    [System.Text.Encoding]::Unicode.GetString($Header, 0x24, $n).Split([char]0)[0]
}

function Get-PS5Gta6ContainerName {
    param([Parameter(Mandatory = $true)][string]$Name)
    "$Name~" + ([PS5Tools.Gta6Hash]::Fnv1a64($Name)).ToString('x16')
}

function Get-PS5Gta6Manifest {
    param([Parameter(Mandatory = $true)][string]$Name)
    $ms = New-Object System.IO.MemoryStream
    foreach ($s in @($Name, $Name, 'Save Game Data', 'Save Game Header')) {
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($s)
        $len = [System.BitConverter]::GetBytes([uint32]$bytes.Length)
        $ms.Write($len, 0, 4)
        $ms.Write($bytes, 0, $bytes.Length)
    }
    , $ms.ToArray()
}

function Get-PS5Gta6CurrentVersionPath {
    # Path of the highest committed vN folder of a container, or $null.
    param([Parameter(Mandatory = $true)][string]$Container)
    if (-not (Test-Path -LiteralPath $Container -PathType Container)) { return $null }
    $best = Get-ChildItem -LiteralPath $Container -Directory |
        Where-Object { $_.Name -match '^v\d+$' } |
        Sort-Object { [int]$_.Name.Substring(1) } -Descending |
        Select-Object -First 1
    if ($best) { $best.FullName }
}
