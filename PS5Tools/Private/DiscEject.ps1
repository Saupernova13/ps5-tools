# Parses the one-line result the disc-eject payload writes to /data/disc-eject.txt.

function ConvertFrom-PS5DiscEjectResult {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text)

    $pattern = '^time=-?\d+ dev=(\S+) open=(-?\d+) allow=(-?\d+) eject=(-?\d+) result=(ejected|failed)$'
    $match = [regex]::Match($Text.Trim(), $pattern)
    if (-not $match.Success) { throw "Not a disc-eject result line: '$($Text.Trim())'" }
    [pscustomobject]@{
        Ejected    = ($match.Groups[5].Value -eq 'ejected')
        Device     = $match.Groups[1].Value
        OpenError  = [int]$match.Groups[2].Value
        AllowError = [int]$match.Groups[3].Value
        EjectError = [int]$match.Groups[4].Value
    }
}
