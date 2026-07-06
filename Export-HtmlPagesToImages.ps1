[CmdletBinding(DefaultParameterSetName = "Glob")]
param(
    # HTML 文件匹配规则，例如 .\output_*.html。
    [Parameter(Mandatory = $true, Position = 0, ParameterSetName = "Glob")]
    [string]$HtmlGlob,

    # 根目录模式：递归查找目录下的 HTML，并按相对目录层级输出图片。
    [Parameter(Mandatory = $true, ParameterSetName = "Directory")]
    [Alias("Dir", "RootDir")]
    [string]$InputDir,

    # 根目录模式下的 HTML 文件匹配规则。
    [Parameter(ParameterSetName = "Directory")]
    [string]$HtmlPattern = "*.html",

    # 图片输出目录。Glob 模式默认写到 image/<输入文件名>；目录模式默认写到 image/<根目录名> 并保留子目录层级。
    [string]$OutputDir = "",

    # CSS 文件名。默认读取 HTML 同目录里的 size-chart.css。
    [string]$AdjustCssName = "size-chart.css",

    # 输出图片宽度。未传时读取调整 CSS 的 --page-width。
    [int]$Width = 0,

    # 输出图片高度。未传时读取调整 CSS 的 --page-height。
    [int]$Height = 0,

    # JPEG 质量，范围 1-100。100 是最高质量，但 JPEG 格式仍然是有损压缩。
    [Alias("Quality")]
    [int]$JpegQuality = 100,

    # 输出格式：jpg、png 或 both。
    [ValidateSet("jpg", "jpeg", "png", "both")]
    [string]$Format = "jpg",

    # 保留 Edge 截图得到的 PNG。PNG 是真正无损格式。
    [switch]$KeepPng,

    # 显式分析自动缩小字体并写出 fit-text-summary.log。默认不分析。
    [switch]$AnalysisFont
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Read-CssVariables {
    param([string]$Path)

    $variables = @{}
    if (-not (Test-Path $Path)) {
        return $variables
    }

    foreach ($line in Get-Content -Path $Path) {
        $match = [regex]::Match($line, "--(?<name>[A-Za-z0-9_-]+)\s*:\s*(?<value>[^;]+);")
        if ($match.Success) {
            $variables[$match.Groups["name"].Value] = $match.Groups["value"].Value.Trim()
        }
    }
    return $variables
}

function Get-CssInt {
    param(
        [hashtable]$Variables,
        [string]$Name,
        [int]$Default
    )

    if (-not $Variables.ContainsKey($Name)) {
        return $Default
    }

    $match = [regex]::Match([string]$Variables[$Name], "-?\d+(\.\d+)?")
    if (-not $match.Success) {
        return $Default
    }
    return [int][Math]::Round([double]$match.Value)
}

function Get-EdgePath {
    $candidates = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    )

    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    throw "Cannot find Microsoft Edge or Chrome executable."
}

function Get-NodePath {
    $command = Get-Command node -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    $candidates = @(
        (Join-Path $HOME ".cache\codex-runtimes\codex-primary-runtime\dependencies\node\bin\node.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\nodejs\node.exe"),
        "C:\Program Files\nodejs\node.exe",
        "C:\Program Files (x86)\nodejs\node.exe"
    )

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) {
            return $candidate
        }
    }

    return ""
}

function Get-DefaultImageOutputDir {
    param([System.IO.DirectoryInfo]$HtmlDirectory)

    $inputName = $HtmlDirectory.Name
    return Join-Path (Join-Path $PSScriptRoot "image") $inputName
}

function Get-DefaultDirectoryOutputDir {
    param([System.IO.DirectoryInfo]$InputDirectory)

    return Join-Path (Join-Path $PSScriptRoot "image") $InputDirectory.Name
}

function Get-RelativeDirectoryPath {
    param(
        [System.IO.DirectoryInfo]$BaseDirectory,
        [System.IO.DirectoryInfo]$ChildDirectory
    )

    $baseUri = New-Object System.Uri(($BaseDirectory.FullName.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar))
    $childUri = New-Object System.Uri(($ChildDirectory.FullName.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar))
    $relativeUri = $baseUri.MakeRelativeUri($childUri)
    $relativePath = [System.Uri]::UnescapeDataString($relativeUri.ToString()).Replace("/", [System.IO.Path]::DirectorySeparatorChar)
    return $relativePath.TrimEnd([System.IO.Path]::DirectorySeparatorChar)
}

function Write-FitTextSummary {
    param(
        [System.IO.FileInfo]$HtmlFile,
        [string]$EdgePath,
        [int]$Width,
        [int]$Height,
        [string]$LogPath
    )

    $nodePath = Get-NodePath
    $summaryScript = Join-Path $PSScriptRoot "collect_fit_text_summary.js"
    if ([string]::IsNullOrWhiteSpace($nodePath) -or -not (Test-Path $summaryScript)) {
        $line = "字体自动缩小汇总已跳过 $($HtmlFile.Name)：未找到 Node.js 辅助环境。"
        Add-Content -Path $LogPath -Value $line -Encoding UTF8
        Write-Host $line
        return
    }

    $json = & $nodePath $summaryScript --edge $EdgePath --html $HtmlFile.FullName --width $Width --height $Height 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($json)) {
        $line = "字体自动缩小汇总失败：$($HtmlFile.Name)。"
        Add-Content -Path $LogPath -Value $line -Encoding UTF8
        Write-Host $line
        return
    }

    $summary = $json | ConvertFrom-Json
    $total = [int]$summary.total
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add("字体自动缩小汇总 $($HtmlFile.Name)：$total 处")
    if ($total -eq 0) {
        Add-Content -Path $LogPath -Value @($lines) -Encoding UTF8
        Write-Host $lines[0]
        return
    }

    $columnParts = @()
    foreach ($property in $summary.byColumn.PSObject.Properties | Sort-Object Name) {
        $columnParts += ("{0}={1}" -f $property.Name, $property.Value)
    }
    if ($columnParts.Count -gt 0) {
        [void]$lines.Add("  按列统计：" + ($columnParts -join ", "))
    }

    foreach ($item in $summary.byText | Sort-Object column, text, finalFontSize) {
        [void]$lines.Add(("  {0}：""{1}"" x{2} -> {3}px" -f $item.column, $item.text, $item.count, $item.finalFontSize))
    }

    Add-Content -Path $LogPath -Value @($lines) -Encoding UTF8
    foreach ($line in $lines) {
        Write-Host $line
    }
}

function Convert-PngToJpeg {
    param(
        [string]$PngPath,
        [string]$JpegPath,
        [int]$Quality
    )

    Add-Type -AssemblyName System.Drawing
    $bitmap = [System.Drawing.Image]::FromFile($PngPath)
    try {
        $jpegCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
            Where-Object { $_.MimeType -eq "image/jpeg" } |
            Select-Object -First 1

        $encoder = [System.Drawing.Imaging.Encoder]::Quality
        $encoderParameters = New-Object System.Drawing.Imaging.EncoderParameters(1)
        $encoderParameters.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter($encoder, [long]$Quality)
        $bitmap.Save($JpegPath, $jpegCodec, $encoderParameters)
    }
    finally {
        $bitmap.Dispose()
    }
}

function Export-HtmlFilesToImages {
    param(
        [System.IO.FileInfo[]]$HtmlFiles,
        [string]$TargetOutputDir,
        [string]$HtmlLabel,
        [string]$EdgePath,
        [string]$UserDataDir,
        [int]$RequestedWidth,
        [int]$RequestedHeight,
        [string]$CssName,
        [string]$OutputFormat,
        [int]$Quality,
        [string]$JpegNameSuffix,
        [switch]$ShouldKeepPng,
        [switch]$ShouldAnalysisFont
    )

    if ($HtmlFiles.Count -eq 0) {
        return
    }

    $cssPath = Join-Path $HtmlFiles[0].DirectoryName $CssName
    $cssVariables = Read-CssVariables -Path $cssPath
    $exportWidth = $RequestedWidth
    $exportHeight = $RequestedHeight
    if ($exportWidth -le 0) {
        $exportWidth = Get-CssInt -Variables $cssVariables -Name "page-width" -Default 2000
    }
    if ($exportHeight -le 0) {
        $exportHeight = Get-CssInt -Variables $cssVariables -Name "page-height" -Default 1800
    }

    New-Item -ItemType Directory -Path $TargetOutputDir -Force | Out-Null
    $resolvedOutputDir = (Resolve-Path $TargetOutputDir).Path
    $fitTextLogPath = Join-Path $resolvedOutputDir "fit-text-summary.log"
    if ($ShouldAnalysisFont) {
        Set-Content -Path $fitTextLogPath -Value @(
            "字体自动缩小汇总"
            "生成时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
            "HTML：$HtmlLabel"
            "输出格式：$OutputFormat"
            "输出尺寸：${exportWidth}x${exportHeight}"
            "JPEG质量：$Quality"
            ""
        ) -Encoding UTF8
    }

    foreach ($htmlFile in $HtmlFiles) {
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($htmlFile.Name)
        $pngPath = Join-Path $resolvedOutputDir ($baseName + ".png")
        $jpgPath = Join-Path $resolvedOutputDir ($baseName + $JpegNameSuffix + ".jpg")
        $fileUrl = (New-Object System.Uri($htmlFile.FullName)).AbsoluteUri

        $arguments = @(
            "--headless=new",
            "--disable-gpu",
            "--disable-extensions",
            "--disable-component-update",
            "--no-first-run",
            "--no-default-browser-check",
            "--hide-scrollbars",
            "--force-device-scale-factor=1",
            "--window-size=$exportWidth,$exportHeight",
            "--user-data-dir=$UserDataDir",
            "--screenshot=$pngPath",
            $fileUrl
        )

        $browserStdout = Join-Path $resolvedOutputDir ($baseName + ".browser.out.log")
        $browserStderr = Join-Path $resolvedOutputDir ($baseName + ".browser.err.log")
        $process = Start-Process -FilePath $EdgePath -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden -RedirectStandardError $browserStderr -RedirectStandardOutput $browserStdout
        if ($process.ExitCode -ne 0) {
            throw "Browser screenshot failed for $($htmlFile.Name) with exit code $($process.ExitCode)."
        }
        if (-not (Test-Path $pngPath)) {
            $logText = ""
            if (Test-Path $browserStdout) { $logText += Get-Content -Path $browserStdout -Raw }
            if (Test-Path $browserStderr) { $logText += Get-Content -Path $browserStderr -Raw }
            throw "Browser did not create screenshot: $pngPath`n$logText"
        }

        $writtenPaths = New-Object System.Collections.ArrayList
        if ($OutputFormat -eq "jpg" -or $OutputFormat -eq "both") {
            Convert-PngToJpeg -PngPath $pngPath -JpegPath $jpgPath -Quality $Quality
            [void]$writtenPaths.Add($jpgPath)
        }
        if ($OutputFormat -eq "png" -or $OutputFormat -eq "both" -or $ShouldKeepPng) {
            [void]$writtenPaths.Add($pngPath)
        }

        if ($ShouldAnalysisFont) {
            Write-FitTextSummary -HtmlFile $htmlFile -EdgePath $EdgePath -Width $exportWidth -Height $exportHeight -LogPath $fitTextLogPath
        }
        if ($OutputFormat -ne "png" -and $OutputFormat -ne "both" -and -not $ShouldKeepPng) {
            Remove-Item -LiteralPath $pngPath
        }
        Remove-Item -LiteralPath $browserStdout, $browserStderr -ErrorAction SilentlyContinue
        Write-Host ("Wrote " + (@($writtenPaths) -join ", "))
    }
}

$quality = [Math]::Min(100, [Math]::Max(1, $JpegQuality))
$normalizedFormat = $Format.ToLowerInvariant()
if ($normalizedFormat -eq "jpeg") {
    $normalizedFormat = "jpg"
}
$jpegNameSuffix = if ($quality -ne 100) { "_q$quality" } else { "" }

$edgePath = Get-EdgePath
$userDataDir = Join-Path ([System.IO.Path]::GetTempPath()) ("size-chart-edge-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $userDataDir -Force | Out-Null

try {
    if ($PSCmdlet.ParameterSetName -eq "Directory") {
        $inputDirectory = Get-Item -LiteralPath $InputDir
        if (-not $inputDirectory.PSIsContainer) {
            throw "InputDir is not a directory: $InputDir"
        }

        $rootOutputDir = $OutputDir
        if ([string]::IsNullOrWhiteSpace($rootOutputDir)) {
            $rootOutputDir = Get-DefaultDirectoryOutputDir -InputDirectory $inputDirectory
        }

        $allHtmlFiles = @(Get-ChildItem -LiteralPath $inputDirectory.FullName -Recurse -File -Filter $HtmlPattern | Sort-Object DirectoryName, Name)
        if ($allHtmlFiles.Count -eq 0) {
            throw "No HTML files matched under $($inputDirectory.FullName): $HtmlPattern"
        }

        $groups = $allHtmlFiles | Group-Object DirectoryName | Sort-Object Name
        foreach ($group in $groups) {
            $groupFiles = @($group.Group | Sort-Object Name)
            $htmlDirectory = $groupFiles[0].Directory
            $relativeDirectory = Get-RelativeDirectoryPath -BaseDirectory $inputDirectory -ChildDirectory $htmlDirectory
            $targetOutputDir = if ([string]::IsNullOrWhiteSpace($relativeDirectory)) {
                $rootOutputDir
            }
            else {
                Join-Path $rootOutputDir $relativeDirectory
            }
            $label = Join-Path $htmlDirectory.FullName $HtmlPattern
            Export-HtmlFilesToImages -HtmlFiles $groupFiles -TargetOutputDir $targetOutputDir -HtmlLabel $label -EdgePath $edgePath -UserDataDir $userDataDir -RequestedWidth $Width -RequestedHeight $Height -CssName $AdjustCssName -OutputFormat $normalizedFormat -Quality $quality -JpegNameSuffix $jpegNameSuffix -ShouldKeepPng:$KeepPng -ShouldAnalysisFont:$AnalysisFont
        }
    }
    else {
        $htmlFiles = @(Get-ChildItem -Path $HtmlGlob | Sort-Object Name)
        if ($htmlFiles.Count -eq 0) {
            throw "No HTML files matched: $HtmlGlob"
        }

        if ([string]::IsNullOrWhiteSpace($OutputDir)) {
            $OutputDir = Get-DefaultImageOutputDir -HtmlDirectory $htmlFiles[0].Directory
        }

        Export-HtmlFilesToImages -HtmlFiles $htmlFiles -TargetOutputDir $OutputDir -HtmlLabel $HtmlGlob -EdgePath $edgePath -UserDataDir $userDataDir -RequestedWidth $Width -RequestedHeight $Height -CssName $AdjustCssName -OutputFormat $normalizedFormat -Quality $quality -JpegNameSuffix $jpegNameSuffix -ShouldKeepPng:$KeepPng -ShouldAnalysisFont:$AnalysisFont
    }
}
finally {
    if (Test-Path $userDataDir) {
        Remove-Item -LiteralPath $userDataDir -Recurse -Force
    }
}
