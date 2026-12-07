[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [switch]$IconOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing

$scriptsDir = $PSScriptRoot
$skillDir = Split-Path -Parent $scriptsDir
$repoRoot = Split-Path -Parent (Split-Path -Parent $skillDir)
$assetsDir = Join-Path $skillDir "assets"
if (-not (Test-Path -LiteralPath $assetsDir)) {
    New-Item -ItemType Directory -Path $assetsDir -Force | Out-Null
}

$icoPath = Join-Path $assetsDir "app.ico"
$csPath = Join-Path $assetsDir "SetupLauncher.cs"
$exePath = Join-Path $repoRoot "Setup.exe"

function New-RoundedRectPath {
    param([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $R * 2.0
    $path.AddArc($X, $Y, $d, $d, 180, 90)
    $path.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $path.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90)
    $path.AddArc($X, $Y + $H - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function Render-IconPngBytes {
    param([int]$Size)
    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.Clear([System.Drawing.Color]::Transparent)

        $s = [float]$Size
        $pad = $s * 0.06
        $w = $s - ($pad * 2.0)
        $r = $w * 0.24

        # Modern Fluent Indigo-Blue Gradient Squircle Background
        $bgPath = New-RoundedRectPath -X $pad -Y $pad -W $w -H $w -R $r
        $pt1 = New-Object System.Drawing.PointF($pad, $pad)
        $pt2 = New-Object System.Drawing.PointF(($pad + $w), ($pad + $w))
        $c1 = [System.Drawing.Color]::FromArgb(255, 37, 99, 235)   # #2563EB Royal Blue
        $c2 = [System.Drawing.Color]::FromArgb(255, 79, 70, 229)   # #4F46E5 Indigo
        $bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($pt1, $pt2, $c1, $c2)
        $g.FillPath($bgBrush, $bgPath)

        # Subtle top inner highlight rim
        $rimPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(65, 255, 255, 255), [Math]::Max(1.0, $s * 0.02))
        $g.DrawPath($rimPen, $bgPath)

        # Clean Geometric 3-Node Multi-Agent Hub Symbol (Coordinator top, 2 Executors bottom)
        $topX = $s * 0.50; $topY = $s * 0.29
        $leftX = $s * 0.29; $leftY = $s * 0.67
        $rightX = $s * 0.71; $rightY = $s * 0.67

        # Connecting triangle links
        $linkWidth = [Math]::Max(1.4, $s * 0.065)
        $linkPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(220, 191, 219, 254), $linkWidth)
        $linkPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $linkPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawLine($linkPen, $topX, $topY, $leftX, $leftY)
        $g.DrawLine($linkPen, $topX, $topY, $rightX, $rightY)
        $g.DrawLine($linkPen, $leftX, $leftY, $rightX, $rightY)

        # Central lock/sync core dot
        $coreR = $s * 0.055
        $coreBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 56, 189, 248)) # Cyan accent
        $g.FillEllipse($coreBrush, ($s * 0.50 - $coreR), ($s * 0.54 - $coreR), ($coreR * 2.0), ($coreR * 2.0))

        # 3 Agent Nodes (crisp white with subtle indigo ring on top coordinator)
        $whiteBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
        $coordR = $s * 0.125
        $execR = $s * 0.105

        $g.FillEllipse($whiteBrush, ($topX - $coordR), ($topY - $coordR), ($coordR * 2.0), ($coordR * 2.0))
        $g.FillEllipse($whiteBrush, ($leftX - $execR), ($leftY - $execR), ($execR * 2.0), ($execR * 2.0))
        $g.FillEllipse($whiteBrush, ($rightX - $execR), ($rightY - $execR), ($execR * 2.0), ($execR * 2.0))

        # Inner accent dot on Coordinator node to signify hierarchy
        if ($Size -ge 32) {
            $inR = $s * 0.045
            $inBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 37, 99, 235))
            $g.FillEllipse($inBrush, ($topX - $inR), ($topY - $inR), ($inR * 2.0), ($inR * 2.0))
            $inBrush.Dispose()
        }

        $bgPath.Dispose(); $bgBrush.Dispose(); $rimPen.Dispose(); $linkPen.Dispose(); $coreBrush.Dispose(); $whiteBrush.Dispose()

        $ms = New-Object System.IO.MemoryStream
        try {
            $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
            return $ms.ToArray()
        } finally {
            $ms.Dispose()
        }
    } finally {
        $g.Dispose()
        $bmp.Dispose()
    }
}

# Build multi-resolution PNG-backed ICO (16, 32, 48, 64, 128, 256)
$sizes = @(16, 32, 48, 64, 128, 256)
$pngList = New-Object System.Collections.Generic.List[byte[]]
foreach ($sz in $sizes) {
    $pngList.Add((Render-IconPngBytes -Size $sz))
}

$fs = [System.IO.File]::Open($icoPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
$bw = New-Object System.IO.BinaryWriter($fs)
try {
    # ICONDIR header
    $bw.Write([uint16]0)             # Reserved
    $bw.Write([uint16]1)             # Type = 1 (ICO)
    $bw.Write([uint16]$sizes.Count)  # Count

    $offset = 6 + (16 * $sizes.Count)
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $sz = $sizes[$i]
        $bytes = $pngList[$i]
        $dimByte = if ($sz -ge 256) { [byte]0 } else { [byte]$sz }
        $bw.Write($dimByte)              # Width
        $bw.Write($dimByte)              # Height
        $bw.Write([byte]0)               # ColorCount
        $bw.Write([byte]0)               # Reserved
        $bw.Write([uint16]1)             # Planes
        $bw.Write([uint16]32)            # BitCount
        $bw.Write([uint32]$bytes.Length) # BytesInRes
        $bw.Write([uint32]$offset)       # ImageOffset
        $offset += $bytes.Length
    }
    foreach ($bytes in $pngList) {
        $bw.Write($bytes)
    }
} finally {
    $bw.Dispose()
    $fs.Dispose()
}
Write-Output "[ICON OK] Generated multi-resolution icon: $icoPath ($($sizes -join ',') px)"

if ($IconOnly) { exit 0 }

# Compile Setup.exe with Windows built-in .NET Framework 4.x csc.exe
$cscCandidates = @(
    "C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
    "C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)
$cscPath = $null
foreach ($c in $cscCandidates) {
    if (Test-Path -LiteralPath $c) { $cscPath = $c; break }
}
if (-not $cscPath) {
    throw "Built-in .NET Framework csc.exe not found."
}
if (-not (Test-Path -LiteralPath $csPath)) {
    throw "Launcher source not found: $csPath"
}

$out = & $cscPath /nologo /optimize+ /target:winexe "/win32icon:$icoPath" "/out:$exePath" $csPath 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "csc.exe failed (exit $LASTEXITCODE): $($out -join "`n")"
}
$fi = Get-Item -LiteralPath $exePath
Write-Output "[EXE OK] Compiled Setup.exe: $exePath ($($fi.Length) bytes, icon embedded)"
