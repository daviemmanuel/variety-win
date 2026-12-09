# SPDX-License-Identifier: GPL-3.0-only
param([switch]$AutoStart)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing -ErrorAction Stop
trap {
    [void][Windows.Forms.MessageBox]::Show(
        $_.Exception.Message, 'Variety - Erro', 'OK', 'Error')
    break
}
Add-Type -ErrorAction Stop -TypeDefinition @"
using System.Runtime.InteropServices;

public static class VarietyDesktop
{
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SystemParametersInfo(uint action, uint parameter, string path, uint flags);
}
"@

$stateDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Variety'
$configPath = Join-Path $stateDirectory 'windows.json'
$downloadsDirectory = Join-Path $stateDirectory 'downloads'
$onlineSources = [ordered]@{
    Bing = 'Bing'; NatGeo = 'National Geographic'; Wallhaven = 'Wallhaven'; APOD = 'NASA APOD'
    EarthView = 'Google Earth View'; Unsplash = 'Unsplash'; Flickr = 'Flickr'
    Reddit = 'Reddit'; ArtStation = 'ArtStation'; MediaRSS = 'Media RSS'
}
$sourceDescriptions = @{
    Bing = 'Foto do dia'; NatGeo = 'Foto do dia'; APOD = 'Foto astronômica do dia'
    EarthView = 'Imagens de satélite'
}
$queryDefaults = @{
    Wallhaven = 'nature'; Unsplash = 'nature'; Flickr = 'landscape'; Reddit = 'wallpapers'
    ArtStation = ''; MediaRSS = ''
}
$localSources = [ordered]@{ Local = 'Pasta local'; Favorites = 'Favoritos'; Fetched = 'Imagens importadas' }
$favoritesDirectory = Join-Path $stateDirectory 'favorites'
$startupShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'Variety for Windows.lnk'
$launcherPath = Join-Path $PSScriptRoot 'Variety.exe'
$sourceCatalogs = @{}
$displayModes = [ordered]@{
    'Padrão do Windows' = $null
    'Preencher' = @('10', '0')
    'Ajustar' = @('6', '0')
    'Esticar' = @('2', '0')
    'Centralizar' = @('0', '0')
    'Lado a lado' = @('0', '1')
    'Estender' = @('22', '0')
}
$extraDefaults = @{
    DisplayMode = 'Padrão do Windows'; Quotes = $false; QuoteText = ''; Clock = $false
    QuoteMinutes = 5
    SlideSeconds = 5; SlideSource = 'Downloads'; Landscape = $false; MinimumSize = $false
    SingleClick = $false; PeriodicDownloads = $true; DownloadMinutes = 15
}

function Get-ActiveQuote {
    if ($settings.QuoteText.Trim()) { return $settings.QuoteText.Trim() }
    $now = [datetime]::UtcNow
    if ($rotation.Quote -and $now -lt $rotation.NextQuote) { return $rotation.Quote }
    if (-not $rotation.ContainsKey('QuoteCollection')) {
        $quoteFile = Join-Path $PSScriptRoot '..\variety\plugins\builtin\quotes\quotes.txt'
        $rotation.QuoteCollection = @()
        if ([IO.File]::Exists($quoteFile)) {
            $rotation.QuoteCollection = @(
                ([IO.File]::ReadAllText($quoteFile) -split '(?m)^[.%][ \t\r]*\n') |
                    ForEach-Object { $_.Trim() } |
                    Where-Object { $_.Length -ge 5 -and $_.Length -le 220 } |
                    Select-Object -Unique
            )
        }
    }
    $rotation.NextQuote = $now.AddMinutes($settings.QuoteMinutes)
    $options = @($rotation.QuoteCollection | Where-Object { $_ -ne $rotation.Quote })
    if ($options.Count -gt 0) { $rotation.Quote = $options | Get-Random }
    return $rotation.Quote
}

function Get-CurrentWallpaperSource {
    if ($rotation.Position -ge 0) { return $history[$rotation.Position] }
    if ([IO.File]::Exists($rotation.CurrentPath)) { return $rotation.CurrentPath }
    $desktop = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name Wallpaper -ErrorAction SilentlyContinue
    $path = $desktop.Wallpaper
    if (-not [IO.File]::Exists($path)) { return }
    if ([IO.Path]::GetDirectoryName($path) -eq $stateDirectory -and
        [IO.Path]::GetFileName($path) -like 'wallpaper-*.bmp') {
        $originPath = Join-Path $stateDirectory 'wallpaper-origin.txt'
        if ([IO.File]::Exists($originPath)) {
            $original = [IO.File]::ReadAllText($originPath)
            if ([IO.File]::Exists($original)) { return $original }
        }
        return
    }
    return $path
}

function Get-WallpaperVisibleArea($image, [string]$style, [string]$tile, $screen) {
    $width = [double]$image.Width
    $height = [double]$image.Height
    $left = 0.0
    $top = 0.0
    if ($style -in '10', '22') {
        $scale = [Math]::Max($screen.Width / $width, $screen.Height / $height)
        $left = ($width - $screen.Width / $scale) / 2
        $top = ($height - $screen.Height / $scale) / 2
        $width = $screen.Width / $scale
        $height = $screen.Height / $scale
    } elseif ($style -eq '0') {
        $width = [Math]::Min($width, $screen.Width)
        $height = [Math]::Min($height, $screen.Height)
        if ($tile -ne '1') {
            $left = ($image.Width - $width) / 2
            $top = ($image.Height - $height) / 2
        }
    }
    return [Drawing.RectangleF]::new($left, $top, $width, $height)
}

function Write-WallpaperImage($image, [string]$destination) {
    if (-not $settings.Clock -and -not $settings.Quotes) {
        $image.Save($destination, [Drawing.Imaging.ImageFormat]::Bmp)
        return
    }
    $canvas = [Drawing.Bitmap]::new($image)
    $graphics = [Drawing.Graphics]::FromImage($canvas)
    $backdrop = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(160, 0, 0, 0))
    try {
        $display = $displayModes[$settings.DisplayMode]
        if ($display) {
            $style = $display[0]
            $tile = $display[1]
        } else {
            $desktop = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue
            $style = $desktop.WallpaperStyle
            $tile = $desktop.TileWallpaper
        }
        $screen = if ($style -eq '22') { [Windows.Forms.SystemInformation]::VirtualScreen }
            else { [Windows.Forms.Screen]::PrimaryScreen.Bounds }
        $area = Get-WallpaperVisibleArea $canvas $style $tile $screen
        $fontSize = [Math]::Max(8, $area.Width / 49)
        $font = [Drawing.Font]::new('Segoe UI', [single]$fontSize, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
        try {
            $margin = [single]([Math]::Min($area.Width, $area.Height) * 0.04)
            $left = [single]($area.Left + $margin)
            $upper = [single]($area.Top + $margin)
            $width = [single]($area.Width - 2 * $margin)
            $padding = [single]([Math]::Min(9, $width * 0.1))
            if ($settings.Clock) {
                $now = Get-Date
                $clockText = $now.ToString('HH:mm') + '  ' + $now.ToString('d')
                $size = $graphics.MeasureString($clockText, $font)
                $graphics.FillRectangle($backdrop, $left, $upper, $size.Width + 2 * $padding, $size.Height + 12)
                $graphics.DrawString($clockText, $font, [Drawing.Brushes]::White, $left + $padding, $upper + 6)
            }
            if ($settings.Quotes) {
                $quote = Get-ActiveQuote
                if ($quote) {
                    $textWidth = [int][Math]::Max(1, $width - 2 * $padding)
                    $size = $graphics.MeasureString($quote, $font, $textWidth)
                    $height = [single][Math]::Min($size.Height + 12, $area.Height - 2 * $margin)
                    $top = [single]($area.Bottom - $margin - $height)
                    $graphics.FillRectangle($backdrop, $left, $top, $width, $height)
                    $textArea = [Drawing.RectangleF]::new($left + $padding, $top + 6, $textWidth, [Math]::Max(1, $height - 12))
                    $graphics.DrawString($quote, $font, [Drawing.Brushes]::White, $textArea)
                }
            }
            $canvas.Save($destination, [Drawing.Imaging.ImageFormat]::Bmp)
        } finally { $font.Dispose() }
    } finally {
        $backdrop.Dispose()
        $graphics.Dispose()
        $canvas.Dispose()
    }
}

function Test-WallpaperFilter([string]$path) {
    if (-not $settings.Landscape -and -not $settings.MinimumSize) { return $true }
    $image = [Drawing.Image]::FromFile($path)
    try {
        if ($settings.Landscape -and $image.Width -le $image.Height) { return $false }
        if ($settings.MinimumSize) {
            $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
            return $image.Width -ge ($screen.Width / 2) -and $image.Height -ge ($screen.Height / 2)
        }
        return $true
    } finally { $image.Dispose() }
}

function Set-DesktopWallpaper($path) {
    $image = [Drawing.Image]::FromFile($path)
    $temporaryPath = $null
    try {
        $temporaryPath = Join-Path $stateDirectory ('wallpaper-' + [Guid]::NewGuid() + '.bmp')
        Write-WallpaperImage $image $temporaryPath
        $display = $displayModes[$settings.DisplayMode]
        if ($display) {
            Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value $display[0] -ErrorAction Stop
            Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value $display[1] -ErrorAction Stop
        }
        if (-not [VarietyDesktop]::SystemParametersInfo(20, 0, $temporaryPath, 3)) {
            throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
        }
    } catch {
        if ($temporaryPath) { Remove-Item -LiteralPath $temporaryPath -ErrorAction SilentlyContinue }
        throw
    } finally {
        $image.Dispose()
    }
    if ($rotation.CurrentPath -ne $path) {
        $rotation.CurrentPath = $path
        try { [IO.File]::WriteAllText((Join-Path $stateDirectory 'wallpaper-origin.txt'), $path) }
        catch { Show-Status ('Origem da imagem: ' + $_.Exception.Message) }
    }
    if ($settings.Clock) { $rotation.LastClockMinute = (Get-Date).ToString('yyyyMMddHHmm') }

    Get-ChildItem -LiteralPath $stateDirectory -Filter 'wallpaper-*.bmp' -File |
        Where-Object FullName -ne $temporaryPath |
        Remove-Item -ErrorAction SilentlyContinue
}

function Save-Settings {
    try {
        $temporaryConfig = "$configPath.tmp"
        $settings | ConvertTo-Json | Set-Content -LiteralPath $temporaryConfig -Encoding UTF8 -ErrorAction Stop
        if ([IO.File]::Exists($configPath)) {
            [IO.File]::Replace($temporaryConfig, $configPath, [NullString]::Value)
        } else {
            [IO.File]::Move($temporaryConfig, $configPath)
        }
    } catch {
        Show-Status ('Configurações: ' + $_.Exception.Message)
    }
}

function Show-Status($message) {
    $tray.ShowBalloonTip(4000, 'Variety', $message, [Windows.Forms.ToolTipIcon]::Info)
}

function Add-WallpaperToHistory([string]$path) {
    $history.Add($path)
    if ($history.Count -gt 100) { $history.RemoveAt(0) }
    $rotation.Position = $history.Count - 1
    Update-ControlWindow
}

function Show-SavedWallpaper($item) {
    try {
        Set-DesktopWallpaper $item.Path
        if ($item.Position -ge 0) { $rotation.Position = $item.Position }
        else { Add-WallpaperToHistory $item.Path }
        Update-Timer
        Update-ControlWindow
    } catch {
        Show-Status ('Falha ao aplicar a imagem: ' + $_.Exception.Message)
    }
}

function Add-SavedWallpaperItem($parent, [string]$path, [int]$position = -1) {
    $item = $parent.DropDownItems.Add([IO.Path]::GetFileName($path).Replace('&', '&&'))
    $item.Tag = @{ Path = $path; Position = $position }
    $item.Checked = $rotation.Position -ge 0 -and $history[$rotation.Position] -eq $path
    $item.add_Click({ param($sender, $eventArgs) Show-SavedWallpaper $sender.Tag })
}

function Clear-Submenu($parent) {
    while ($parent.DropDownItems.Count -gt 0) {
        $item = $parent.DropDownItems[0]
        $parent.DropDownItems.RemoveAt(0)
        $item.Dispose()
    }
}

function Save-Favorite {
    try {
        $path = $history[$rotation.Position]
        [void][IO.Directory]::CreateDirectory($favoritesDirectory)
        $hash = (Get-FileHash -LiteralPath $path -ErrorAction Stop).Hash.Substring(0, 12)
        $name = [IO.Path]::GetFileNameWithoutExtension($path) + '-' + $hash + [IO.Path]::GetExtension($path)
        $destination = Join-Path $favoritesDirectory $name
        if (-not [IO.File]::Exists($destination)) { [IO.File]::Copy($path, $destination) }
        Show-Status 'Imagem salva nos favoritos.'
        Update-ControlWindow
    } catch {
        Show-Status ('Favoritos: ' + $_.Exception.Message)
    }
}

function Update-ControlWindow {
    if (-not $controlWindow.Visible) { return }
    $currentPath = if ($rotation.Position -ge 0) { $history[$rotation.Position] }
    $currentLabel.Text = if ($currentPath) { 'Imagem atual: ' + [IO.Path]::GetFileName($currentPath) }
        else { 'Imagem atual: aguardando a primeira troca' }
    $enabledNames = foreach ($source in $settings.Sources) {
        if ($localSources.Contains($source)) { $localSources[$source] } else { $onlineSources[$source] }
    }
    $sourceLabel.Text = 'Fontes: ' + ($enabledNames -join ', ')
    $controlPause.Text = $pauseItem.Text
    $controlFavorite.Enabled = [bool]$currentPath
    $controlPrevious.Enabled = $rotation.Position -gt 0
    foreach ($list in @($controlHistory, $controlDownloads, $controlFavorites)) {
        $selectedPath = $list.SelectedItem.Path
        $list.Items.Clear()
        if ($list -eq $controlHistory) {
            for ($index = $history.Count - 1; $index -ge 0; $index--) {
                [void]$list.Items.Add([pscustomobject]@{
                    Name = [IO.Path]::GetFileName($history[$index]); Path = $history[$index]; Position = $index
                })
            }
        } else {
            $directory = if ($list -eq $controlDownloads) { $downloadsDirectory } else { $favoritesDirectory }
            $files = Get-ChildItem -LiteralPath $directory -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object Extension -in '.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tiff', '.tif' |
                Sort-Object LastWriteTime -Descending
            foreach ($file in $files) {
                [void]$list.Items.Add([pscustomobject]@{
                    Name = $file.Name; Path = $file.FullName; Position = -1
                })
            }
        }
        for ($index = 0; $index -lt $list.Items.Count; $index++) {
            if ($list.Items[$index].Path -eq $selectedPath) {
                $list.SelectedIndex = $index
                break
            }
        }
    }
    Update-GalleryPreview
}

function Show-Slideshow($owner, [string]$source, [int]$seconds) {
    $folder = switch ($source) {
        'Favoritos' { $favoritesDirectory }
        'Pasta local' { $settings.Folder }
        default { $downloadsDirectory }
    }
    $files = @()
    if ($folder -and [IO.Directory]::Exists($folder)) {
        $files = @(Get-ChildItem -LiteralPath $folder -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object Extension -in '.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tiff', '.tif' |
            Sort-Object Name)
    }
    if ($files.Count -eq 0) {
        [void][Windows.Forms.MessageBox]::Show($owner, 'Nenhuma imagem disponível na fonte escolhida.', 'Variety')
        return
    }
    $slides = [Windows.Forms.Form]::new()
    $slides.Text = 'Variety'
    $slides.StartPosition = 'Manual'
    $slides.FormBorderStyle = 'None'
    $slides.Bounds = [Windows.Forms.Screen]::FromControl($owner).Bounds
    $slides.KeyPreview = $true
    $picture = [Windows.Forms.PictureBox]::new()
    $picture.Dock = 'Fill'
    $picture.BackColor = [Drawing.Color]::Black
    $picture.SizeMode = 'Zoom'
    $slides.Controls.Add($picture)
    $slideTimer = [Windows.Forms.Timer]::new()
    $slideTimer.Interval = $seconds * 1000
    $slideState = @{ Index = 0 }
    $advance = {
        for ($attempt = 0; $attempt -lt $files.Count; $attempt++) {
            $path = $files[$slideState.Index].FullName
            $slideState.Index = ($slideState.Index + 1) % $files.Count
            try {
                $image = [Drawing.Image]::FromFile($path)
                try { $frame = [Drawing.Bitmap]::new($image) }
                finally { $image.Dispose() }
                if ($picture.Image) { $picture.Image.Dispose() }
                $picture.Image = $frame
                return
            } catch { continue }
        }
        $slides.Close()
    }
    $slideTimer.add_Tick($advance)
    $slides.add_Shown($advance)
    $slides.add_KeyDown({
        param($sender, $eventArgs)
        if ($eventArgs.KeyCode -eq 'Escape') { $slides.Close() }
        elseif ($eventArgs.KeyCode -in 'Right', 'Space') { & $advance }
    })
    $picture.add_DoubleClick({ $slides.Close() })
    try {
        $slideTimer.Start()
        [void]$slides.ShowDialog($owner)
    } finally {
        $slideTimer.Dispose()
        if ($picture.Image) { $picture.Image.Dispose() }
        $slides.Dispose()
    }
}

function Add-PreferenceControl($page, [string]$type, [string]$text, [int]$top, [int]$width = 700, [int]$height = 28) {
    $control = New-Object "System.Windows.Forms.$type"
    $control.Text = $text
    $control.SetBounds(14, $top, $width, $height)
    $page.Controls.Add($control)
    return $control
}

function Import-Wallpaper($owner) {
    $picker = [Windows.Forms.OpenFileDialog]::new()
    $picker.Filter = 'Imagens|*.jpg;*.jpeg;*.png;*.bmp;*.gif;*.tiff;*.tif'
    $picker.Multiselect = $true
    try {
        if ($picker.ShowDialog($owner) -ne 'OK') { return }
        [void][IO.Directory]::CreateDirectory($downloadsDirectory)
        foreach ($path in $picker.FileNames) {
            $hash = (Get-FileHash -LiteralPath $path -ErrorAction Stop).Hash.Substring(0, 12)
            $name = [IO.Path]::GetFileNameWithoutExtension($path) + '-' + $hash + [IO.Path]::GetExtension($path)
            $target = Join-Path $downloadsDirectory $name
            if (-not [IO.File]::Exists($target)) { [IO.File]::Copy($path, $target) }
        }
        Update-ControlWindow
    } catch { Show-Status ('Importação: ' + $_.Exception.Message) }
    finally { $picker.Dispose() }
}

function Update-GalleryPreview {
    $list = $tabs.SelectedTab.Controls[0]
    $path = $list.SelectedItem.Path
    if (-not $path -and $rotation.Position -ge 0) { $path = $history[$rotation.Position] }
    $applyImage.Enabled = [bool]$list.SelectedItem
    if ($galleryPreview.Image -and $galleryPreview.Tag -eq $path) { return }
    $oldImage = $galleryPreview.Image
    $galleryPreview.Image = $null
    $galleryPreview.Tag = $path
    if ($oldImage) { $oldImage.Dispose() }
    if (-not $path) { return }
    try {
        $image = [Drawing.Image]::FromFile($path)
        try { $galleryPreview.Image = [Drawing.Bitmap]::new($image) }
        finally { $image.Dispose() }
    } catch {
        $applyImage.Enabled = $false
    }
}

function Set-VarietyStartup([bool]$enabled) {
    if (-not $enabled) {
        if ([IO.File]::Exists($startupShortcut)) { [IO.File]::Delete($startupShortcut) }
        return
    }
    if (-not [IO.File]::Exists($launcherPath)) { throw 'O arquivo Variety.exe não foi encontrado.' }
    $shell = New-Object -ComObject WScript.Shell -ErrorAction Stop
    $shortcut = $shell.CreateShortcut($startupShortcut)
    $shortcut.TargetPath = $launcherPath
    $shortcut.Arguments = '--autostart'
    $shortcut.WorkingDirectory = [IO.Path]::GetDirectoryName($launcherPath)
    $shortcut.Description = 'Iniciar o Variety na bandeja'
    $shortcut.Save()
}

function Show-Preferences {
    if ($rotation.PreferencesOpen) {
        if ($rotation.PreferencesDialog.WindowState -eq 'Minimized') {
            $rotation.PreferencesDialog.WindowState = 'Normal'
        }
        $rotation.PreferencesDialog.Activate()
        return
    }
    $rotation.PreferencesOpen = $true
    $dialog = [Windows.Forms.Form]::new()
    $rotation.PreferencesDialog = $dialog
    try {
        $dialog.Text = 'Preferências do Variety'
        $dialog.Icon = $appIcon
        $dialog.StartPosition = 'CenterScreen'
        $dialog.ClientSize = [Drawing.Size]::new(780, 500)
        $dialog.FormBorderStyle = 'Sizable'
        $dialog.MinimumSize = $dialog.Size
        $dialog.MaximizeBox = $true
        $dialog.MinimizeBox = $true
        $pages = [Windows.Forms.TabControl]::new()
        $pages.SetBounds(12, 12, 756, 429)
        $pages.Anchor = 'Top, Bottom, Left, Right'
        $dialog.Controls.Add($pages)
        $general = [Windows.Forms.TabPage]::new('Geral')
        $pages.TabPages.Add($general)
        $preferencePages = @{}
        foreach ($name in @('Wallpaper', 'Quotes', 'Clock', 'Slideshow', 'Downloading', 'Filtering', 'Customize', 'Tips', 'Changelog', 'Donate')) {
            $page = [Windows.Forms.TabPage]::new($name)
            $pages.TabPages.Add($page)
            $preferencePages[$name] = $page
        }
        $downloading = $preferencePages.Downloading

        $rotationGroup = [Windows.Forms.GroupBox]::new()
        $rotationGroup.Text = 'Geral'
        $rotationGroup.SetBounds(12, 12, 724, 123)
        $rotationGroup.Anchor = 'Top, Left, Right'
        $general.Controls.Add($rotationGroup)
        $startWithWindows = [Windows.Forms.CheckBox]::new()
        $startWithWindows.Text = 'Iniciar o Variety ao entrar no Windows'
        $startWithWindows.Checked = [IO.File]::Exists($startupShortcut)
        $startWithWindows.SetBounds(12, 25, 320, 24)
        $rotationGroup.Controls.Add($startWithWindows)
        $automatic = [Windows.Forms.CheckBox]::new()
        $automatic.Text = 'Trocar a cada'
        $automatic.Checked = -not $settings.Paused
        $automatic.SetBounds(12, 55, 120, 24)
        $rotationGroup.Controls.Add($automatic)
        $interval = [Windows.Forms.ComboBox]::new()
        $interval.DropDownStyle = 'DropDownList'
        $interval.SetBounds(136, 55, 105, 24)
        foreach ($minutes in $intervals) { [void]$interval.Items.Add("$minutes min") }
        $interval.SelectedIndex = [array]::IndexOf($intervals, $settings.Minutes)
        $rotationGroup.Controls.Add($interval)
        $changeOnStart = [Windows.Forms.CheckBox]::new()
        $changeOnStart.Text = 'Trocar papel de parede ao iniciar'
        $changeOnStart.Checked = $settings.ChangeOnStart
        $changeOnStart.SetBounds(12, 85, 280, 24)
        $rotationGroup.Controls.Add($changeOnStart)
        $internet = [Windows.Forms.CheckBox]::new()
        $internet.Text = 'Usar acesso à internet'
        $internet.Checked = $settings.UseInternet
        $internet.SetBounds(536, 26, 178, 24)
        $internet.Anchor = 'Top, Right'
        $rotationGroup.Controls.Add($internet)

        $sourceGroup = [Windows.Forms.GroupBox]::new()
        $sourceGroup.Text = 'Imagens'
        $sourceGroup.SetBounds(12, 145, 724, 174)
        $sourceGroup.Anchor = 'Top, Left, Right'
        $general.Controls.Add($sourceGroup)
        $draft = @{ Folder = $settings.Folder; Queries = $settings.SourceQueries.Clone() }
        $sourceList = [Windows.Forms.ListView]::new()
        $sourceList.View = 'Details'
        $sourceList.FullRowSelect = $true
        $sourceList.HideSelection = $false
        $sourceList.MultiSelect = $false
        $sourceList.CheckBoxes = $true
        $sourceList.SetBounds(12, 23, 552, 112)
        $sourceList.Anchor = 'Top, Left, Right'
        [void]$sourceList.Columns.Add('Ativa', 65)
        [void]$sourceList.Columns.Add('Tipo', 143)
        [void]$sourceList.Columns.Add('Localização', 327)
        $sourceRows = @{}
        foreach ($source in $onlineSources.Keys) {
            $row = $sourceList.Items.Add('')
            $row.Tag = $source
            $sourceRows[$source] = $row
            [void]$row.SubItems.Add($onlineSources[$source])
            $description = if ($draft.Queries.ContainsKey($source)) { $draft.Queries[$source] } else { $sourceDescriptions[$source] }
            [void]$row.SubItems.Add([string]$description)
        }
        foreach ($source in $localSources.Keys) {
            $row = $sourceList.Items.Add('')
            $row.Tag = $source
            $sourceRows[$source] = $row
            [void]$row.SubItems.Add($localSources[$source])
            [void]$row.SubItems.Add([string](Get-LocalSourceFolder $source $draft.Folder))
        }
        $localRow = $sourceRows.Local
        foreach ($row in $sourceList.Items) { $row.Checked = $row.Tag -in $settings.Sources }
        $sourceGroup.Controls.Add($sourceList)
        $queryLabel = [Windows.Forms.Label]::new()
        $queryLabel.Text = 'Busca ou endereço'
        $queryLabel.SetBounds(12, 142, 125, 22)
        $sourceGroup.Controls.Add($queryLabel)
        $queryEntry = [Windows.Forms.TextBox]::new()
        $queryEntry.MaxLength = 2048
        $queryEntry.Enabled = $false
        $queryEntry.SetBounds(140, 140, 424, 24)
        $queryEntry.Anchor = 'Top, Left, Right'
        $queryEntry.add_TextChanged({
            if (-not $queryEntry.Tag) { return }
            $draft.Queries[$queryEntry.Tag] = $queryEntry.Text
            $sourceRows[$queryEntry.Tag].SubItems[2].Text = $queryEntry.Text
        })
        $sourceList.add_SelectedIndexChanged({
            $source = if ($sourceList.SelectedItems.Count) { $sourceList.SelectedItems[0].Tag }
            $queryEntry.Tag = $null
            $queryEntry.Enabled = $source -and $draft.Queries.ContainsKey($source)
            $queryEntry.Text = if ($queryEntry.Enabled) { $draft.Queries[$source] } else { '' }
            if ($queryEntry.Enabled) { $queryEntry.Tag = $source }
        })
        $sourceGroup.Controls.Add($queryEntry)
        $categoryLabel = [Windows.Forms.Label]::new()
        $categoryLabel.Text = 'Categorias Wallhaven'
        $categoryLabel.SetBounds(576, 93, 140, 17)
        $categoryLabel.Anchor = 'Top, Right'
        $sourceGroup.Controls.Add($categoryLabel)
        $categories = [Windows.Forms.CheckBox[]]@(for ($index = 0; $index -lt 3; $index++) {
            $category = [Windows.Forms.CheckBox]::new()
            $category.Text = @('Geral', 'Anime', 'Pessoas')[$index]
            $category.Checked = $settings.WallhavenCategories[$index] -eq '1'
            $category.SetBounds(576, (110 + 18 * $index), 120, 18)
            $category.Anchor = 'Top, Right'
            $sourceGroup.Controls.Add($category)
            $category
        })
        $browse = [Windows.Forms.Button]::new()
        $browse.Text = 'Escolher pasta...'
        $browse.SetBounds(576, 23, 136, 29)
        $browse.Anchor = 'Top, Right'
        $browse.add_Click({
            $picker = [Windows.Forms.FolderBrowserDialog]::new()
            try {
                $picker.SelectedPath = $draft.Folder
                if ($picker.ShowDialog($dialog) -eq 'OK') {
                    $draft.Folder = $picker.SelectedPath
                    $localRow.SubItems[2].Text = $draft.Folder
                    $localRow.Checked = $true
                }
            } finally { $picker.Dispose() }
        })
        $sourceGroup.Controls.Add($browse)
        $openSource = [Windows.Forms.Button]::new()
        $openSource.Text = 'Abrir pasta'
        $openSource.SetBounds(576, 59, 136, 29)
        $openSource.Anchor = 'Top, Right'
        $openSource.add_Click({
            $selectedSource = if ($sourceList.SelectedItems.Count -gt 0) { $sourceList.SelectedItems[0].Tag }
                else { $settings.Sources | Select-Object -First 1 }
            $path = if ($localSources.Contains($selectedSource)) {
                Get-LocalSourceFolder $selectedSource $draft.Folder
            } else {
                $categoryMask = ($categories | ForEach-Object { [int]$_.Checked }) -join ''
                $sourceFolder = Get-SourceDownloadFolder $selectedSource ([string]$draft.Queries[$selectedSource]).Trim() $categoryMask
                [void][IO.Directory]::CreateDirectory($sourceFolder)
                $sourceFolder
            }
            if ([IO.Directory]::Exists($path)) { Invoke-Item -LiteralPath $path }
        })
        $sourceGroup.Controls.Add($openSource)
        $favoriteLocation = [Windows.Forms.TextBox]::new()
        $favoriteLocation.ReadOnly = $true
        $favoriteLocation.Text = $favoritesDirectory
        $favoriteLocation.SetBounds(12, 23, 700, 24)
        $favoriteLocation.Anchor = 'Top, Left, Right'
        $favoriteGroup = [Windows.Forms.GroupBox]::new()
        $favoriteGroup.Text = 'Pasta de favoritos'
        $favoriteGroup.SetBounds(12, 329, 724, 57)
        $favoriteGroup.Anchor = 'Top, Left, Right'
        $favoriteGroup.Controls.Add($favoriteLocation)
        $general.Controls.Add($favoriteGroup)

        $location = [Windows.Forms.TextBox]::new()
        $location.ReadOnly = $true
        $location.Text = $downloadsDirectory
        $location.SetBounds(14, 49, 700, 24)
        $downloading.Controls.Add($location)
        [void](Add-PreferenceControl $downloading Label 'Pasta de downloads e imagens importadas' 16)
        $openFolder = [Windows.Forms.Button]::new()
        $openFolder.Text = 'Abrir pasta de downloads'
        $openFolder.SetBounds(14, 84, 180, 30)
        $openFolder.add_Click({
            [void][IO.Directory]::CreateDirectory($downloadsDirectory)
            Invoke-Item -LiteralPath $downloadsDirectory
        })
        $downloading.Controls.Add($openFolder)
        $import = Add-PreferenceControl $downloading Button 'Importar imagens...' 123 180
        $import.add_Click({ Import-Wallpaper $dialog })
        $periodicDownloads = Add-PreferenceControl $downloading CheckBox 'Buscar imagens automaticamente' 173 320
        $periodicDownloads.Checked = $settings.PeriodicDownloads
        [void](Add-PreferenceControl $downloading Label 'Intervalo entre buscas (minutos)' 209)
        $downloadMinutes = Add-PreferenceControl $downloading NumericUpDown '' 237 115
        $downloadMinutes.Minimum = 1
        $downloadMinutes.Maximum = 1440
        $downloadMinutes.Value = $settings.DownloadMinutes
        $downloadMinutes.Enabled = $periodicDownloads.Checked
        $periodicDownloads.add_CheckedChanged({ $downloadMinutes.Enabled = $periodicDownloads.Checked })

        $wallpaper = $preferencePages.Wallpaper
        [void](Add-PreferenceControl $wallpaper Label 'Alinhamento e escala' 16)
        $displayMode = Add-PreferenceControl $wallpaper ComboBox '' 49 265
        $displayMode.DropDownStyle = 'DropDownList'
        foreach ($name in $displayModes.Keys) { [void]$displayMode.Items.Add($name) }
        $displayMode.SelectedItem = $settings.DisplayMode

        $quoteEnabled = Add-PreferenceControl $preferencePages.Quotes CheckBox 'Mostrar uma citação sobre o papel de parede' 16
        $quoteEnabled.Checked = $settings.Quotes
        [void](Add-PreferenceControl $preferencePages.Quotes Label 'Citação personalizada. Deixe em branco para usar a coleção do Variety.' 55)
        $quoteText = Add-PreferenceControl $preferencePages.Quotes TextBox '' 86 700 102
        $quoteText.Multiline = $true
        $quoteText.ScrollBars = 'Vertical'
        $quoteText.MaxLength = 220
        $quoteText.Text = $settings.QuoteText
        [void](Add-PreferenceControl $preferencePages.Quotes Label 'Intervalo entre citações da coleção (minutos)' 202)
        $quoteMinutes = Add-PreferenceControl $preferencePages.Quotes NumericUpDown '' 234 115
        $quoteMinutes.Minimum = 1
        $quoteMinutes.Maximum = 1440
        $quoteMinutes.Value = $settings.QuoteMinutes
        $updateQuoteControls = {
            $quoteText.Enabled = $quoteEnabled.Checked
            $quoteMinutes.Enabled = $quoteEnabled.Checked -and -not $quoteText.Text.Trim()
        }
        $quoteEnabled.add_CheckedChanged({ & $updateQuoteControls })
        $quoteText.add_TextChanged({ & $updateQuoteControls })
        & $updateQuoteControls

        $clockEnabled = Add-PreferenceControl $preferencePages.Clock CheckBox 'Mostrar o relógio e a data sobre o papel de parede' 16
        $clockEnabled.Checked = $settings.Clock
        [void](Add-PreferenceControl $preferencePages.Clock Label 'O relógio usa a data e a hora locais do Windows.' 56)

        $slidePage = $preferencePages.Slideshow
        [void](Add-PreferenceControl $slidePage Label 'Imagens da apresentação' 16)
        $slideSource = Add-PreferenceControl $slidePage ComboBox '' 49 265
        $slideSource.DropDownStyle = 'DropDownList'
        $slideSource.Items.AddRange(@('Downloads', 'Favoritos', 'Pasta local'))
        $slideSource.SelectedItem = $settings.SlideSource
        [void](Add-PreferenceControl $slidePage Label 'Intervalo entre imagens (segundos)' 90)
        $slideSeconds = Add-PreferenceControl $slidePage NumericUpDown '' 120 105
        $slideSeconds.Minimum = 1
        $slideSeconds.Maximum = 300
        $slideSeconds.Value = $settings.SlideSeconds
        $startSlides = Add-PreferenceControl $slidePage Button 'Iniciar apresentação' 163 180
        $startSlides.add_Click({ Show-Slideshow $dialog $slideSource.SelectedItem $slideSeconds.Value })
        [void](Add-PreferenceControl $slidePage Label 'Pressione Esc para sair da apresentação.' 203)

        $landscape = Add-PreferenceControl $preferencePages.Filtering CheckBox 'Usar apenas imagens na horizontal' 16
        $landscape.Checked = $settings.Landscape
        $minimum = Add-PreferenceControl $preferencePages.Filtering CheckBox 'Exigir pelo menos 50% da largura e da altura do monitor principal' 55
        $minimum.Checked = $settings.MinimumSize

        $singleClick = Add-PreferenceControl $preferencePages.Customize CheckBox 'Abrir preferências com um clique no ícone da bandeja' 16
        $singleClick.Checked = $settings.SingleClick
        $openFavoritesFolder = Add-PreferenceControl $preferencePages.Customize Button 'Abrir pasta de favoritos' 58 180
        $openFavoritesFolder.add_Click({
            [void][IO.Directory]::CreateDirectory($favoritesDirectory)
            Invoke-Item -LiteralPath $favoritesDirectory
        })

        $tips = $preferencePages.Tips
        [void](Add-PreferenceControl $tips Label '• Na bandeja, abra a galeria para rever o histórico, os downloads e os favoritos.' 20)
        [void](Add-PreferenceControl $tips Label '• Selecione uma foto na galeria para conferir a prévia antes de aplicar.' 55)
        [void](Add-PreferenceControl $tips Label '• No menu da bandeja, use Pausar trocas para manter a imagem atual.' 90)
        $project = Add-PreferenceControl $tips Button 'Abrir repositório do Variety para Windows' 138 285
        $project.add_Click({ Start-Process 'https://github.com/daviemmanuel/variety-win' })

        $changes = Add-PreferenceControl $preferencePages.Changelog TextBox '' 12 718 344
        $changes.ReadOnly = $true
        $changes.Multiline = $true
        $changes.ScrollBars = 'Vertical'
        $changes.Text = "Variety para Windows`r`n`r`nPreferências com as abas do Variety, galeria com prévia, fontes locais e do Bing e integração com a bandeja."
        $upstreamChanges = Join-Path $PSScriptRoot '..\CHANGELOG.txt'
        if (Test-Path -LiteralPath $upstreamChanges) {
            $changes.AppendText("`r`n`r`nVariety original`r`n`r`n" +
                ((Get-Content -LiteralPath $upstreamChanges -Raw -Encoding UTF8) -replace '\r?\n', "`r`n"))
        }
        $changes.Select(0, 0)

        [void](Add-PreferenceControl $preferencePages.Donate Label 'Apoie o Variety original, criado por Peter Levi para Linux.' 16)
        $donate = Add-PreferenceControl $preferencePages.Donate Button 'Doar ao projeto original via PayPal' 53 260
        $donate.add_Click({
            Start-Process 'https://www.paypal.com/donate/?business=DHQUELMQRQW46&no_recurring=0&item_name=Variety+Wallpaper+Changer&currency_code=EUR'
        })

        $save = [Windows.Forms.Button]::new()
        $save.Text = 'Salvar'
        $save.SetBounds(584, 455, 86, 30)
        $save.Anchor = 'Bottom, Right'
        $save.add_Click({
            if ($sourceList.CheckedItems.Count -eq 0) {
                [void][Windows.Forms.MessageBox]::Show($dialog, 'Marque pelo menos uma fonte de imagens.', 'Variety')
                return
            }
            if ($localRow.Checked -and -not [IO.Directory]::Exists($draft.Folder)) {
                [void][Windows.Forms.MessageBox]::Show($dialog, 'Escolha uma pasta de imagens.', 'Variety')
                return
            }
            foreach ($source in @('ArtStation', 'MediaRSS')) {
                if ($sourceRows[$source].Checked -and -not $draft.Queries[$source].Trim()) {
                    [void][Windows.Forms.MessageBox]::Show($dialog, ('Informe o endereço ou a conta de ' + $onlineSources[$source] + '.'), 'Variety')
                    return
                }
            }
            if ($sourceRows.Wallhaven.Checked -and -not ($categories | Where-Object Checked)) {
                [void][Windows.Forms.MessageBox]::Show($dialog, 'Marque pelo menos uma categoria do Wallhaven.', 'Variety')
                return
            }
            try {
                if ($startWithWindows.Checked -ne [IO.File]::Exists($startupShortcut)) {
                    Set-VarietyStartup $startWithWindows.Checked
                }
                $dialog.DialogResult = 'OK'
            } catch {
                [void][Windows.Forms.MessageBox]::Show($dialog, $_.Exception.Message, 'Variety - Inicialização')
            }
        })
        $cancel = [Windows.Forms.Button]::new()
        $cancel.Text = 'Cancelar'
        $cancel.SetBounds(682, 455, 86, 30)
        $cancel.Anchor = 'Bottom, Right'
        $cancel.DialogResult = 'Cancel'
        $dialog.Controls.AddRange(@($save, $cancel))
        $dialog.AcceptButton = $save
        $dialog.CancelButton = $cancel
        if ($dialog.ShowDialog($controlWindow) -eq 'OK') {
            $enabledSources = @($sourceList.CheckedItems | ForEach-Object Tag)
            $categoryMask = ($categories | ForEach-Object { [int]$_.Checked }) -join ''
            if ($categoryMask -eq '000') { $categoryMask = '111' }
            $sourceChanged = ($settings.Sources -join ',') -ne ($enabledSources -join ',') -or
                ('Local' -in $enabledSources -and $settings.Folder -ne $draft.Folder) -or
                ('Wallhaven' -in $enabledSources -and $settings.WallhavenCategories -ne $categoryMask)
            foreach ($source in $queryDefaults.Keys) {
                $query = $draft.Queries[$source].Trim()
                if ($source -in $enabledSources -and $settings.SourceQueries[$source] -ne $query) { $sourceChanged = $true }
                $settings.SourceQueries[$source] = $query
            }
            $settings.Folder = $draft.Folder
            $settings.WallhavenCategories = $categoryMask
            $settings.ChangeOnStart = $changeOnStart.Checked
            $settings.UseInternet = $internet.Checked
            $settings.Paused = -not $automatic.Checked
            $settings.Minutes = $intervals[$interval.SelectedIndex]
            $renderChanged = $settings.DisplayMode -ne $displayMode.SelectedItem -or
                $settings.Clock -ne $clockEnabled.Checked -or
                $settings.Quotes -ne $quoteEnabled.Checked -or $settings.QuoteText -ne $quoteText.Text
            if ($settings.QuoteMinutes -ne [int]$quoteMinutes.Value) {
                $rotation.NextQuote = [datetime]::UtcNow.AddMinutes([int]$quoteMinutes.Value)
            }
            if ($settings.Quotes -ne $quoteEnabled.Checked -or $settings.QuoteText -ne $quoteText.Text) {
                $rotation.Quote = $null
                $rotation.NextQuote = $null
            }
            $settings.DisplayMode = $displayMode.SelectedItem
            $settings.Clock = $clockEnabled.Checked
            $settings.Quotes = $quoteEnabled.Checked
            $settings.QuoteText = $quoteText.Text
            $settings.QuoteMinutes = [int]$quoteMinutes.Value
            $settings.SlideSource = $slideSource.SelectedItem
            $settings.SlideSeconds = [int]$slideSeconds.Value
            $settings.Landscape = $landscape.Checked
            $settings.MinimumSize = $minimum.Checked
            $settings.SingleClick = $singleClick.Checked
            $settings.PeriodicDownloads = $periodicDownloads.Checked
            $settings.DownloadMinutes = [int]$downloadMinutes.Value
            foreach ($option in $intervalMenu.DropDownItems) { $option.Checked = $option.Tag -eq $settings.Minutes }
            if ($sourceChanged) { Set-ImageSources $enabledSources }
            else {
                Save-Settings
                Update-Timer
                Update-DownloadSchedule
                Queue-EnabledSourceDownloads
            }
            if ($renderChanged) {
                try {
                    $currentWallpaper = Get-CurrentWallpaperSource
                    if ($currentWallpaper) { Set-DesktopWallpaper $currentWallpaper }
                } catch { Show-Status $_.Exception.Message }
            }
        }
    } finally {
        $dialog.Dispose()
        $rotation.PreferencesDialog = $null
        $rotation.PreferencesOpen = $false
    }
}

function Show-ControlWindow {
    $controlWindow.Show()
    if ($controlWindow.WindowState -eq 'Minimized') { $controlWindow.WindowState = 'Normal' }
    Update-ControlWindow
    $controlWindow.Activate()
}

function Get-LocalSourceFolder([string]$source, [string]$localFolder) {
    switch ($source) {
        'Local' { $localFolder }
        'Favorites' { $favoritesDirectory }
        'Fetched' { $downloadsDirectory }
    }
}

function Get-SourceDownloadFolder([string]$source, [string]$query, [string]$categories) {
    $folder = Join-Path $downloadsDirectory $source
    if (-not $queryDefaults.ContainsKey($source)) { return $folder }
    if ($source -eq 'Wallhaven' -and $categories -ne '111') { $query = $categories + ':' + $query }
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $algorithm.ComputeHash([Text.Encoding]::UTF8.GetBytes($query))
        return Join-Path $folder ([BitConverter]::ToString($hash, 0, 12).Replace('-', ''))
    } finally { $algorithm.Dispose() }
}

function Get-OnlineWallpaper {
    param($source, $query, $folder, $catalog, $categories)
    $imageEntry = {
        param($url)
        if ($url -notmatch '^https?://[^\s]+\.(jpg|jpeg|png)(?:[?#][^\s]*)?$') { return }
        $extension = $Matches[1]
        $digest = [Security.Cryptography.SHA256]::Create()
        try {
            $hash = $digest.ComputeHash([Text.Encoding]::UTF8.GetBytes($url))
            @{ Name = [BitConverter]::ToString($hash, 0, 16).Replace('-', '') + '.' + $extension; Url = $url }
        } finally { $digest.Dispose() }
    }
    [void][IO.Directory]::CreateDirectory($folder)
    if ([datetime]::UtcNow -ge $catalog.RefreshAfter) {
        $catalog.RefreshAfter = [datetime]::UtcNow.AddMinutes(5)
        $catalog.Images = @(switch ($source) {
            'Bing' {
                $archive = Invoke-RestMethod -Uri 'https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=pt-BR' -TimeoutSec 10 -ErrorAction Stop
                foreach ($item in $archive.images) {
                    if ($item.wp -and $item.url -match '^/th\?id=OHR\.' -and $item.startdate -match '^\d{8}$') {
                        @{ Name = $item.startdate + '.jpg'; Url = 'https://www.bing.com' + $item.url }
                    }
                }
            }
            'NatGeo' {
                $page = Invoke-WebRequest -Uri 'https://www.nationalgeographic.com/photo-of-the-day/' -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                $imageTag = [regex]::Match($page.Content, '<meta\b(?=[^>]*\bproperty="og:image")[^>]*\bcontent="([^"]+)"')
                $url = [Net.WebUtility]::HtmlDecode($imageTag.Groups[1].Value)
                if ($url -match '^https://i\.natgeofe\.com/n/([a-f0-9-]{36})/[^/?]+\.(jpg|jpeg|png)(?:\?.*)?$') {
                    @{ Name = $Matches[1] + '.' + $Matches[2]; Url = $url }
                }
            }
            'Wallhaven' {
                $keywords = [Uri]::EscapeDataString($query)
                $archive = Invoke-RestMethod -Uri "https://wallhaven.cc/api/v1/search?q=$keywords&categories=$categories&purity=100&sorting=random" -TimeoutSec 10 -ErrorAction Stop
                foreach ($item in $archive.data) {
                    if ($item.purity -eq 'sfw' -and $item.path -match '^https://w\.wallhaven\.cc/full/[a-z0-9]{2}/(wallhaven-[a-z0-9]+\.(?:jpg|png))$') {
                        @{ Name = $Matches[1]; Url = $item.path }
                    }
                }
            }
            'APOD' {
                $page = Invoke-WebRequest -Uri 'https://science.nasa.gov/apod/' -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                $photo = [regex]::Match($page.Content, 'https://assets\.science\.nasa\.gov/[^"<>\s]*?/apod/[^"<>\s?]+\.(?:jpg|jpeg|png)')
                & $imageEntry $photo.Value
            }
            'EarthView' {
                $root = 'https://new-images-preview-dot-earth-viewer.appspot.com/_api'
                $archive = Invoke-RestMethod -Uri "$root/photos.json" -TimeoutSec 10 -ErrorAction Stop
                $entries = @($archive | Where-Object slug -match '^[a-z0-9-]+$')
                $entry = $entries | Get-Random
                if ($entry) {
                    $photo = Invoke-RestMethod -Uri "$root/$($entry.slug).json" -TimeoutSec 10 -ErrorAction Stop
                    & $imageEntry $photo.photoUrl
                }
            }
            'Flickr' {
                $tags = [Uri]::EscapeDataString($query)
                $feed = Invoke-RestMethod -Uri "https://www.flickr.com/services/feeds/photos_public.gne?tags=$tags&format=json&nojsoncallback=1" -TimeoutSec 10 -ErrorAction Stop
                foreach ($item in $feed.items) {
                    & $imageEntry $item.media.m
                }
            }
            'Unsplash' {
                if (-not $env:VARIETY_UNSPLASH_ACCESS_KEY) { throw 'Configure VARIETY_UNSPLASH_ACCESS_KEY para usar o Unsplash.' }
                $keywords = [Uri]::EscapeDataString($query)
                $auth = @{ Authorization = 'Client-ID ' + $env:VARIETY_UNSPLASH_ACCESS_KEY }
                $archive = Invoke-RestMethod -Uri "https://api.unsplash.com/search/photos?query=$keywords&orientation=landscape&per_page=20" -Headers $auth -TimeoutSec 10 -ErrorAction Stop
                foreach ($photo in $archive.results) {
                    if ($photo.id -match '^[A-Za-z0-9_-]+$' -and
                        $photo.urls.full -match '^https://images\.unsplash\.com/' -and
                        $photo.links.download_location -match '^https://api\.unsplash\.com/photos/[^/]+/download(?:\?|$)') {
                        @{ Name = $photo.id + '.jpg'; Url = $photo.urls.full; Track = $photo.links.download_location }
                    }
                }
            }
            'Reddit' {
                if (-not $env:VARIETY_REDDIT_ACCESS_TOKEN -or -not $env:VARIETY_REDDIT_USERNAME) {
                    throw 'Configure VARIETY_REDDIT_ACCESS_TOKEN e VARIETY_REDDIT_USERNAME para usar o Reddit.'
                }
                if ($query -notmatch '^(?:r/)?([A-Za-z0-9_]{2,21})$') { throw 'Informe o nome do subreddit.' }
                $subreddit = $Matches[1]
                $auth = @{ Authorization = 'Bearer ' + $env:VARIETY_REDDIT_ACCESS_TOKEN }
                $agent = 'windows:variety-win:1.0 (by /u/' + $env:VARIETY_REDDIT_USERNAME + ')'
                $feed = Invoke-RestMethod -Uri "https://oauth.reddit.com/r/$subreddit/hot?limit=30" -Headers $auth -UserAgent $agent -TimeoutSec 10 -ErrorAction Stop
                foreach ($child in $feed.data.children) {
                    if (-not $child.data.over_18) { & $imageEntry $child.data.url_overridden_by_dest }
                }
            }
            'ArtStation' {
                if ($query -notmatch '^(?:https?://(?:www\.)?artstation\.com/)?([a-zA-Z0-9_-]+)(?:\.rss)?/?$') {
                    throw 'Informe o nome de usuário ou o endereço do artista no ArtStation.'
                }
                $page = Invoke-WebRequest -Uri "https://www.artstation.com/$($Matches[1]).rss" -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                foreach ($match in [regex]::Matches($page.Content, '<img\b[^>]*\bsrc="([^"]+)"')) {
                    & $imageEntry ([Net.WebUtility]::HtmlDecode($match.Groups[1].Value))
                }
            }
            'MediaRSS' {
                if ($query -notmatch '^https?://[^\s]+$') { throw 'Informe um endereço HTTP ou HTTPS de um feed Media RSS.' }
                $page = Invoke-WebRequest -Uri $query -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                $xml = [Xml.XmlDocument]::new()
                $xml.XmlResolver = $null
                $xml.LoadXml($page.Content)
                foreach ($entry in $xml.SelectNodes("//*[local-name()='content' and namespace-uri()='http://search.yahoo.com/mrss/' or local-name()='enclosure']")) {
                    & $imageEntry $entry.GetAttribute('url')
                }
            }
        })
        if ($catalog.Images.Count -eq 0) { throw 'Nenhuma imagem retornada pela fonte.' }
        $catalog.RefreshAfter = [datetime]::UtcNow.AddHours(1)
    }
    $attempts = 0
    $failure = $null
    foreach ($item in $catalog.Images) {
        $path = Join-Path $folder $item.Name
        if ([IO.File]::Exists($path)) { continue }
        $partial = "$path.part"
        $attempts++
        try {
            if ($item.Track) {
                $auth = @{ Authorization = 'Client-ID ' + $env:VARIETY_UNSPLASH_ACCESS_KEY }
                $null = Invoke-RestMethod -Uri $item.Track -Headers $auth -TimeoutSec 10 -ErrorAction Stop
            }
            Invoke-WebRequest -Uri $item.Url -UseBasicParsing -OutFile $partial -TimeoutSec 15 -ErrorAction Stop
            $image = [Drawing.Image]::FromFile($partial)
            $image.Dispose()
            [IO.File]::Move($partial, $path)
            return $path
        } catch {
            $failure = $_
            if ($attempts -ge 3) { break }
        } finally {
            if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
        }
    }
    if ($failure) { throw $failure }
    if ($source -in 'Wallhaven', 'EarthView') { $catalog.RefreshAfter = [datetime]::UtcNow }
}

function Move-Wallpaper([int]$direction, [switch]$automatic) {
    $position = $rotation.Position + $direction
    $lastError = $null
    while ($position -ge 0 -and $position -lt $history.Count) {
        try {
            Set-DesktopWallpaper $history[$position]
            $rotation.Position = $position
            Update-ControlWindow
            return
        } catch {
            $lastError = $_.Exception.Message
            $position += $direction
        }
    }
    if ($direction -lt 0) {
        if ($lastError) { Show-Status $lastError }
        else { Show-Status 'Nenhum papel de parede anterior nesta sessão.' }
        return
    }

    if ($download.Worker) {
        if ($download.Request.Prefetch -or $download.Request.Version -ne $rotation.SourceVersion) {
            if (-not $download.Pending -or -not $automatic) {
                $download.Pending = @{ Automatic = $automatic.IsPresent }
            }
        }
        return
    }
    $enabled = @($settings.Sources)
    $first = [array]::IndexOf($enabled, $rotation.LastSource) + 1
    $remaining = [Collections.Generic.Queue[string]]::new()
    for ($index = 0; $index -lt $enabled.Count; $index++) {
        $remaining.Enqueue($enabled[($first + $index) % $enabled.Count])
    }
    $request = @{
        Remaining = $remaining; Automatic = $automatic.IsPresent; Version = $rotation.SourceVersion
        Position = $rotation.Position; LastError = $null
    }
    Continue-WallpaperRotation $request
}

function Continue-WallpaperRotation($request) {
    while ($request.Remaining.Count -gt 0) {
        $source = $request.Remaining.Dequeue()
        $folder = Get-LocalSourceFolder $source $settings.Folder
        if ($onlineSources.Contains($source)) {
            $folder = Get-SourceDownloadFolder $source $settings.SourceQueries[$source] $settings.WallhavenCategories
            if ($settings.UseInternet -and (Start-SourceDownload $source $folder $request)) { return }
        }
        if (Try-SourceWallpaper $source $folder $request) { return }
    }
    if (-not $request.Automatic) {
        if ($request.LastError) { Show-Status $request.LastError }
        else { Show-Status 'Nenhuma outra imagem disponível nas fontes marcadas.' }
    }
}

function Try-SourceWallpaper($source, $folderPath, $request, [string]$preferred = '') {
    if (-not [IO.Directory]::Exists($folderPath)) { return $false }
    try {
        $files = @(Get-ChildItem -LiteralPath $folderPath -File -Recurse:($source -ne 'Fetched') -ErrorAction Stop |
            Where-Object Extension -in '.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tiff', '.tif' |
            Select-Object -ExpandProperty FullName)
    } catch {
        $request.LastError = 'Pasta de imagens: ' + $_.Exception.Message
        return $false
    }

    $current = if ($rotation.Position -ge 0) { $history[$rotation.Position] }
    $candidates = @($files | Where-Object { $_ -ne $current -and $_ -ne $preferred })
    if ($candidates.Count -gt 1) {
        $candidates = @($candidates | Get-Random -Count $candidates.Count)
    }
    if ($preferred) { $candidates = @($preferred) + $candidates }

    foreach ($file in $candidates) {
        try {
            if (-not (Test-WallpaperFilter $file)) { continue }
            Set-DesktopWallpaper $file
        } catch {
            $request.LastError = 'Falha ao aplicar a imagem: ' + $_.Exception.Message
            continue
        }

        $rotation.LastSource = $source
        Add-WallpaperToHistory $file
        return $true
    }

    return $false
}

function Start-SourceDownload([string]$source, [string]$folder, $request) {
    $worker = [Management.Automation.PowerShell]::Create()
    if (-not $sourceCatalogs.ContainsKey($folder)) {
        $sourceCatalogs[$folder] = @{ Images = @(); RefreshAfter = [datetime]::MinValue }
    }
    try {
        [void]$worker.AddScript(
            (Get-Command Get-OnlineWallpaper).Definition
        ).AddArgument($source).AddArgument($settings.SourceQueries[$source]).AddArgument($folder).
            AddArgument($sourceCatalogs[$folder]).AddArgument($settings.WallhavenCategories)
        $download.Operation = $worker.BeginInvoke()
        $download.Source = $source
        $download.Folder = $folder
        $download.Request = $request
        $download.Worker = $worker
        $downloadTimer.Start()
        return $true
    } catch {
        $worker.Dispose()
        $request.LastError = $onlineSources[$source] + ': ' + $_.Exception.Message
        return $false
    }
}

function Queue-EnabledSourceDownloads {
    $download.PrefetchQueue.Clear()
    $download.PrefetchErrors.Clear()
    if (-not $settings.UseInternet) { return }

    foreach ($source in $settings.Sources) {
        if ($onlineSources.Contains($source)) { $download.PrefetchQueue.Enqueue($source) }
    }
    Start-NextPrefetch
}

function Update-DownloadSchedule {
    $prefetchTimer.Stop()
    $prefetchTimer.Interval = $settings.DownloadMinutes * 60000
    if ($settings.PeriodicDownloads -and $settings.UseInternet) {
        foreach ($source in $settings.Sources) {
            if ($onlineSources.Contains($source)) {
                $prefetchTimer.Start()
                return
            }
        }
    }
}

function Start-NextPrefetch {
    if ($download.Worker -or -not $settings.UseInternet) { return }

    while ($download.PrefetchQueue.Count -gt 0) {
        $source = $download.PrefetchQueue.Dequeue()
        $folder = Get-SourceDownloadFolder $source $settings.SourceQueries[$source] $settings.WallhavenCategories
        $request = @{ Prefetch = $true; Version = $rotation.SourceVersion; LastError = $null }
        if (Start-SourceDownload $source $folder $request) { return }
        $download.PrefetchErrors.Add($request.LastError)
    }
    if ($download.PrefetchErrors.Count -gt 0) {
        Show-Status ('Não foi possível baixar de algumas fontes. ' + ($download.PrefetchErrors -join ' | '))
        $download.PrefetchErrors.Clear()
    }
}

function Complete-SourceDownload {
    if (-not $download.Operation.IsCompleted) { return }

    $downloadTimer.Stop()
    $preferred = ''
    $request = $download.Request
    try {
        $result = $download.Worker.EndInvoke($download.Operation)
        if ($result.Count -gt 0) { $preferred = [string]$result[0] }
        if ($download.Worker.HadErrors) { throw $download.Worker.Streams.Error[0] }
    } catch {
        $request.LastError = $onlineSources[$download.Source] + ': ' + $_.Exception.Message
    } finally {
        $download.Worker.Dispose()
        $download.Worker = $null
        $download.Operation = $null
    }

    if ($request.Prefetch -and $request.LastError -and $request.Version -eq $rotation.SourceVersion) {
        $download.PrefetchErrors.Add($request.LastError)
    }
    if ($download.Pending) {
        $pending = $download.Pending
        $download.Pending = $null
        if (-not $pending.Automatic -or -not $settings.Paused) { Move-Wallpaper 1 -Automatic:$pending.Automatic }
    } elseif (-not $request.Prefetch -and $rotation.SourceVersion -eq $request.Version -and
        $rotation.Position -eq $request.Position -and $settings.UseInternet -and
        (-not $request.Automatic -or -not $settings.Paused)) {
        if (-not (Try-SourceWallpaper $download.Source $download.Folder $request $preferred)) {
            Continue-WallpaperRotation $request
        }
    }
    Update-ControlWindow
    Start-NextPrefetch
}

function Update-Timer {
    $timer.Stop()
    $timer.Interval = [int]$settings.Minutes * 60000
    if (-not $settings.Paused) { $timer.Start() }
    $overlayTimer.Enabled = $settings.Clock -or ($settings.Quotes -and -not $settings.QuoteText.Trim())
    $pauseItem.Checked = $settings.Paused
    $pauseItem.Text = if ($settings.Paused) { 'Retomar trocas' } else { 'Pausar trocas' }
    Update-ControlWindow
}

function Set-ImageSources([string[]]$sources) {
    $settings.Sources = @($sources)
    foreach ($option in $sourceItems) { $option.Checked = $option.Tag -in $sources }
    $folderItem.Checked = 'Local' -in $sources
    $rotation.SourceVersion++
    Save-Settings
    if (-not $settings.Paused) { Move-Wallpaper 1 }
    Update-Timer
    Update-DownloadSchedule
    Queue-EnabledSourceDownloads
}

function Select-ImageFolder {
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = 'Selecione a pasta de imagens'
        $dialog.ShowNewFolderButton = $false
        if ($settings.Folder) { $dialog.SelectedPath = $settings.Folder }
        if ($dialog.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) {
            $settings.Folder = $dialog.SelectedPath
            Set-ImageSources @($settings.Sources + 'Local' | Select-Object -Unique)
        }
    } finally {
        $dialog.Dispose()
    }
}

$mutex = [Threading.Mutex]::new($false, 'Local\VarietyWallpaperChanger')
$showWindowEventName = 'Local\VarietyShowControlWindow'
try {
    try { $ownsMutex = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (-not $ownsMutex) {
        if ($AutoStart) { return }
        $existingWindowEvent = $null
        if ([Threading.EventWaitHandle]::TryOpenExisting($showWindowEventName, [ref]$existingWindowEvent)) {
            try { [void]$existingWindowEvent.Set() }
            finally { $existingWindowEvent.Dispose() }
            return
        }
        [void][Windows.Forms.MessageBox]::Show(
            'O Variety já está aberto. Procure o ícone na bandeja, ao lado do relógio. Se estiver oculto, clique na seta ^.',
            'Variety', 'OK', 'Information')
        return
    }

    $showWindowEvent = [Threading.EventWaitHandle]::new($false, 'AutoReset', $showWindowEventName)
    [void][VarietyDesktop]::SetCurrentProcessExplicitAppUserModelID('VarietyWalls.VarietyWin')
    $appIcon = if ([IO.File]::Exists($launcherPath)) { [Drawing.Icon]::ExtractAssociatedIcon($launcherPath) }
    if (-not $appIcon) { $appIcon = [Drawing.SystemIcons]::Application.Clone() }
    [void][IO.Directory]::CreateDirectory($stateDirectory)
    $settings = @{
        Sources = @('Bing'); Folder = ''; Minutes = 15; Paused = $false
        ChangeOnStart = $true; UseInternet = $true
        SourceQueries = $queryDefaults.Clone(); WallhavenCategories = '111'
    }
    foreach ($key in $extraDefaults.Keys) { $settings[$key] = $extraDefaults[$key] }
    $intervals = @(1, 5, 15, 30, 60, 120)
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $saved = Get-Content -LiteralPath $configPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($saved.Folder -is [string]) { $settings.Folder = $saved.Folder }
            $allowedSources = @($onlineSources.Keys) + @($localSources.Keys)
            $savedSources = @($saved.Sources | Where-Object { $_ -in $allowedSources } | Select-Object -Unique)
            if ($savedSources.Count -gt 0) { $settings.Sources = $savedSources }
            elseif ($saved.Source -in $allowedSources) { $settings.Sources = @([string]$saved.Source) }
            elseif ($settings.Folder) { $settings.Sources = @('Local') }
            if (-not $settings.Folder) {
                $settings.Sources = @($settings.Sources | Where-Object { $_ -ne 'Local' })
                if ($settings.Sources.Count -eq 0) { $settings.Sources = @('Bing') }
            }
            if ($saved.WallhavenQuery -is [string] -and $saved.WallhavenQuery.Length -le 150) {
                $settings.SourceQueries.Wallhaven = $saved.WallhavenQuery
            }
            foreach ($source in $queryDefaults.Keys) {
                $value = $saved.SourceQueries.$source
                if ($value -is [string] -and $value.Length -le 2048) { $settings.SourceQueries[$source] = $value }
            }
            if ($saved.WallhavenCategories -match '^(?!000)[01]{3}$') {
                $settings.WallhavenCategories = $saved.WallhavenCategories
            }
            if ($saved.Minutes -in $intervals) { $settings.Minutes = [int]$saved.Minutes }
            if ($saved.Paused -is [bool]) { $settings.Paused = $saved.Paused }
            if ($saved.ChangeOnStart -is [bool]) { $settings.ChangeOnStart = $saved.ChangeOnStart }
            elseif ($settings.Sources.Count -eq 1 -and $settings.Sources[0] -eq 'Local') { $settings.ChangeOnStart = $false }
            if ($saved.UseInternet -is [bool]) { $settings.UseInternet = $saved.UseInternet }
            foreach ($key in @('Quotes', 'Clock', 'Landscape', 'MinimumSize', 'SingleClick', 'PeriodicDownloads')) {
                if ($saved.$key -is [bool]) { $settings[$key] = $saved.$key }
            }
            if ($saved.DownloadMinutes -is [int] -and $saved.DownloadMinutes -ge 1 -and $saved.DownloadMinutes -le 1440) {
                $settings.DownloadMinutes = $saved.DownloadMinutes
            }
            if ($saved.QuoteText -is [string] -and $saved.QuoteText.Length -le 220) { $settings.QuoteText = $saved.QuoteText }
            if ($saved.QuoteMinutes -is [int] -and $saved.QuoteMinutes -ge 1 -and $saved.QuoteMinutes -le 1440) {
                $settings.QuoteMinutes = $saved.QuoteMinutes
            }
            if ($saved.DisplayMode -and $displayModes.Contains($saved.DisplayMode)) { $settings.DisplayMode = $saved.DisplayMode }
            if ($saved.SlideSource -in 'Downloads', 'Favoritos', 'Pasta local') { $settings.SlideSource = $saved.SlideSource }
            if ($saved.SlideSeconds -is [int] -and $saved.SlideSeconds -in (1..300)) { $settings.SlideSeconds = $saved.SlideSeconds }
        } catch {
            $configError = $_.Exception.Message
        }
    }

    $history = [Collections.Generic.List[string]]::new()
    $rotation = @{ Position = -1; SourceVersion = 0 }
    $download = @{
        Worker = $null; Operation = $null; Pending = $null
        PrefetchQueue = [Collections.Generic.Queue[string]]::new()
        PrefetchErrors = [Collections.Generic.List[string]]::new()
    }
    $timer = [Windows.Forms.Timer]::new()
    $overlayTimer = [Windows.Forms.Timer]::new()
    $overlayTimer.Interval = 1000
    $overlayTimer.add_Tick({
        $minute = (Get-Date).ToString('yyyyMMddHHmm')
        $clockDue = $settings.Clock -and $rotation.LastClockMinute -ne $minute
        $quoteDue = $settings.Quotes -and -not $settings.QuoteText.Trim() -and
            (-not $rotation.NextQuote -or [datetime]::UtcNow -ge $rotation.NextQuote)
        if (-not $clockDue -and -not $quoteDue) { return }
        if ($rotation.OverlayRetryAfter -and [datetime]::UtcNow -lt $rotation.OverlayRetryAfter) { return }
        $rotation.LastClockMinute = $minute
        try {
            $path = Get-CurrentWallpaperSource
            if ($path) { Set-DesktopWallpaper $path }
            else { $rotation.OverlayRetryAfter = [datetime]::UtcNow.AddSeconds(30) }
        } catch {
            $rotation.OverlayRetryAfter = [datetime]::UtcNow.AddSeconds(30)
            Show-Status ('Papel de parede: ' + $_.Exception.Message)
        }
    })
    $downloadTimer = [Windows.Forms.Timer]::new()
    $downloadTimer.Interval = 100
    $downloadTimer.add_Tick({ Complete-SourceDownload })
    $prefetchTimer = [Windows.Forms.Timer]::new()
    $prefetchTimer.add_Tick({
        if (-not $download.Worker -and $download.PrefetchQueue.Count -eq 0) {
            Queue-EnabledSourceDownloads
        }
    })
    $windowTimer = [Windows.Forms.Timer]::new()
    $windowTimer.Interval = 200
    $windowTimer.add_Tick({ if ($showWindowEvent.WaitOne(0)) { Show-Preferences } })
    $appContext = [Windows.Forms.ApplicationContext]::new()
    $menu = [Windows.Forms.ContextMenuStrip]::new()
    $tray = [Windows.Forms.NotifyIcon]::new()
    $controlWindow = [Windows.Forms.Form]::new()
    try {
        $previous = $menu.Items.Add('Anterior')
        $previous.add_Click({ Move-Wallpaper -1; Update-Timer })
        $next = $menu.Items.Add('Próxima')
        $next.add_Click({ Move-Wallpaper 1; Update-Timer })
        $pauseItem = $menu.Items.Add('Pausar trocas')
        $pauseItem.add_Click({
            $settings.Paused = -not $settings.Paused
            Save-Settings
            Update-Timer
        })
        [void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
        $current = $menu.Items.Add('Imagem atual')
        $openImage = $current.DropDownItems.Add('Abrir imagem')
        $openImage.add_Click({
            try { Invoke-Item -LiteralPath $history[$rotation.Position] -ErrorAction Stop }
            catch { Show-Status $_.Exception.Message }
        })
        $favorite = $current.DropDownItems.Add('Copiar para favoritos')
        $favorite.add_Click({ Save-Favorite })
        $openFavorites = $current.DropDownItems.Add('Abrir pasta de favoritos')
        $openFavorites.add_Click({
            [void][IO.Directory]::CreateDirectory($favoritesDirectory)
            Invoke-Item -LiteralPath $favoritesDirectory
        })
        $current.add_DropDownOpening({
            $openImage.Enabled = $rotation.Position -ge 0
            $favorite.Enabled = $openImage.Enabled
        })
        $historyMenu = $menu.Items.Add('Histórico')
        [void]$historyMenu.DropDownItems.Add('Nenhuma imagem no histórico')
        $historyMenu.add_DropDownOpening({
            Clear-Submenu $historyMenu
            for ($index = $history.Count - 1; $index -ge [Math]::Max(0, $history.Count - 15); $index--) {
                Add-SavedWallpaperItem $historyMenu $history[$index] $index
            }
            if ($history.Count -eq 0) {
                $historyMenu.DropDownItems.Add('Nenhuma imagem no histórico').Enabled = $false
            }
        })
        $downloadsMenu = $menu.Items.Add('Downloads recentes')
        [void]$downloadsMenu.DropDownItems.Add('Abrir pasta de downloads')
        $downloadsMenu.add_DropDownOpening({
            Clear-Submenu $downloadsMenu
            $openDownloads = $downloadsMenu.DropDownItems.Add('Abrir pasta de downloads')
            $openDownloads.add_Click({
                [void][IO.Directory]::CreateDirectory($downloadsDirectory)
                Invoke-Item -LiteralPath $downloadsDirectory
            })
            $recent = @(Get-ChildItem -LiteralPath $downloadsDirectory -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object Extension -in '.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tiff', '.tif' |
                Sort-Object LastWriteTime -Descending | Select-Object -First 12)
            if ($recent.Count -gt 0) {
                [void]$downloadsMenu.DropDownItems.Add([Windows.Forms.ToolStripSeparator]::new())
                foreach ($file in $recent) { Add-SavedWallpaperItem $downloadsMenu $file.FullName }
            } else {
                $downloadsMenu.DropDownItems.Add('Nenhuma imagem baixada').Enabled = $false
            }
        })
        [void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
        $preferences = $menu.Items.Add('Preferências')
        $openPreferences = $preferences.DropDownItems.Add('Abrir preferências...')
        $openPreferences.add_Click({ Show-Preferences })
        $sources = $preferences.DropDownItems.Add('Fontes')
        $sourceItems = @(foreach ($source in (@($onlineSources.Keys) + @('Favorites', 'Fetched'))) {
            $name = if ($onlineSources.Contains($source)) { $onlineSources[$source] } else { $localSources[$source] }
            $option = $sources.DropDownItems.Add($name)
            $option.Tag = $source
            $option.Checked = $source -in $settings.Sources
            $option.add_Click({
                param($sender, $eventArgs)
                $enabled = if ($sender.Tag -in $settings.Sources) {
                    $settings.Sources | Where-Object { $_ -ne $sender.Tag }
                } else { $settings.Sources + $sender.Tag }
                if ($enabled) { Set-ImageSources @($enabled) }
                else { Show-Status 'Mantenha pelo menos uma fonte marcada.' }
            })
            $option
        })
        $folderItem = $sources.DropDownItems.Add('Escolher pasta local...')
        $folderItem.Checked = 'Local' -in $settings.Sources
        $folderItem.add_Click({ Select-ImageFolder })
        $intervalMenu = $preferences.DropDownItems.Add('Intervalo')
        foreach ($minutes in $intervals) {
            $item = $intervalMenu.DropDownItems.Add("$minutes min")
            $item.Tag = $minutes
            $item.Checked = $settings.Minutes -eq $minutes
            $item.add_Click({
                param($sender, $eventArgs)
                $settings.Minutes = $sender.Tag
                foreach ($option in $intervalMenu.DropDownItems) {
                    $option.Checked = $option -eq $sender
                }
                Save-Settings
                Update-Timer
            })
        }
        $exit = $menu.Items.Add('Sair')
        $exit.add_Click({
            $timer.Stop()
            $overlayTimer.Stop()
            $downloadTimer.Stop()
            $prefetchTimer.Stop()
            $windowTimer.Stop()
            if ($startupTimer) { $startupTimer.Stop() }
            $tray.Visible = $false
            if ($rotation.PreferencesDialog) { $rotation.PreferencesDialog.Close() }
            $appContext.ExitThread()
        })

        $controlWindow.Text = 'Variety'
        $controlWindow.Icon = $appIcon
        $controlWindow.StartPosition = 'CenterScreen'
        $controlWindow.ClientSize = [Drawing.Size]::new(780, 490)
        $controlWindow.MinimumSize = [Drawing.Size]::new(590, 380)
        $controlWindow.add_FormClosing({
            param($sender, $eventArgs)
            if ($eventArgs.CloseReason -eq 'UserClosing') {
                $eventArgs.Cancel = $true
                $sender.Hide()
            }
        })
        $layout = [Windows.Forms.TableLayoutPanel]::new()
        $layout.Dock = 'Fill'
        $layout.Padding = [Windows.Forms.Padding]::new(12)
        $layout.ColumnCount = 1
        $layout.RowCount = 5
        foreach ($height in @(28, 28, 40, 40)) {
            [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute', $height))
        }
        [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent', 100))
        $controlWindow.Controls.Add($layout)
        $currentLabel = [Windows.Forms.Label]::new()
        $sourceLabel = [Windows.Forms.Label]::new()
        foreach ($label in @($currentLabel, $sourceLabel)) {
            $label.AutoEllipsis = $true
            $label.Dock = 'Fill'
        }
        $layout.Controls.Add($currentLabel, 0, 0)
        $layout.Controls.Add($sourceLabel, 0, 1)
        $actions = [Windows.Forms.FlowLayoutPanel]::new()
        $preferencesBar = [Windows.Forms.FlowLayoutPanel]::new()
        $layout.Controls.Add($actions, 0, 2)
        $layout.Controls.Add($preferencesBar, 0, 3)
        foreach ($bar in @($actions, $preferencesBar)) { $bar.Dock = 'Fill'; $bar.WrapContents = $false }
        foreach ($action in @($previous, $next, $pauseItem, $favorite, $exit)) {
            $button = [Windows.Forms.Button]::new()
            $button.Text = $action.Text
            $button.AutoSize = $true
            $button.Tag = $action
            $button.add_Click({ param($sender, $eventArgs) $sender.Tag.PerformClick() })
            $actions.Controls.Add($button)
        }
        $controlPrevious = $actions.Controls[0]
        $controlPause = $actions.Controls[2]
        $controlFavorite = $actions.Controls[3]
        $preferencesButton = [Windows.Forms.Button]::new()
        $preferencesButton.Text = 'Preferências...'
        $preferencesButton.AutoSize = $true
        $preferencesButton.add_Click({ Show-Preferences })
        $preferencesBar.Controls.Add($preferencesButton)
        $applyImage = [Windows.Forms.Button]::new()
        $applyImage.Text = 'Aplicar imagem selecionada'
        $applyImage.AutoSize = $true
        $applyImage.add_Click({
            $selected = $tabs.SelectedTab.Controls[0].SelectedItem
            if ($selected) { Show-SavedWallpaper $selected }
        })
        $preferencesBar.Controls.Add($applyImage)
        $gallery = [Windows.Forms.TableLayoutPanel]::new()
        $gallery.Dock = 'Fill'
        $gallery.ColumnCount = 2
        $gallery.RowCount = 1
        [void]$gallery.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent', 44))
        [void]$gallery.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent', 56))
        $layout.Controls.Add($gallery, 0, 4)
        $tabs = [Windows.Forms.TabControl]::new()
        $tabs.Dock = 'Fill'
        $gallery.Controls.Add($tabs, 0, 0)
        $galleryPreview = [Windows.Forms.PictureBox]::new()
        $galleryPreview.Dock = 'Fill'
        $galleryPreview.SizeMode = 'Zoom'
        $galleryPreview.BackColor = [Drawing.SystemColors]::ControlDark
        $gallery.Controls.Add($galleryPreview, 1, 0)
        $controlHistory = [Windows.Forms.ListBox]::new()
        $controlDownloads = [Windows.Forms.ListBox]::new()
        $controlFavorites = [Windows.Forms.ListBox]::new()
        $tabs.TabPages.Add('Histórico')
        $tabs.TabPages.Add('Downloads recentes')
        $tabs.TabPages.Add('Favoritos')
        $tabs.TabPages[0].Controls.Add($controlHistory)
        $tabs.TabPages[1].Controls.Add($controlDownloads)
        $tabs.TabPages[2].Controls.Add($controlFavorites)
        $tabs.add_SelectedIndexChanged({ Update-GalleryPreview })
        foreach ($list in @($controlHistory, $controlDownloads, $controlFavorites)) {
            $list.Dock = 'Fill'
            $list.DisplayMember = 'Name'
            $list.add_SelectedIndexChanged({ Update-GalleryPreview })
            $list.add_DoubleClick({
                param($sender, $eventArgs)
                if ($sender.SelectedItem) { Show-SavedWallpaper $sender.SelectedItem }
            })
        }
        $showWindow = [Windows.Forms.ToolStripMenuItem]::new('Abrir galeria')
        $showWindow.add_Click({ Show-ControlWindow })
        $menu.Items.Insert(0, $showWindow)

        $timer.add_Tick({ Move-Wallpaper 1 -Automatic })
        $tray.Icon = $appIcon
        $tray.Text = 'Variety'
        $tray.ContextMenuStrip = $menu
        $tray.add_MouseClick({
            param($sender, $eventArgs)
            if ($settings.SingleClick -and $eventArgs.Button -eq [Windows.Forms.MouseButtons]::Left) {
                Show-Preferences
            }
        })
        $tray.add_MouseDoubleClick({
            param($sender, $eventArgs)
            if (-not $settings.SingleClick -and $eventArgs.Button -eq [Windows.Forms.MouseButtons]::Left) {
                Show-Preferences
            }
        })
        $tray.Visible = $true
        $windowTimer.Start()
        Update-Timer
        Update-DownloadSchedule
        if ($configError) { Show-Status ('Configurações: ' + $configError) }
        $startupTimer = [Windows.Forms.Timer]::new()
        $startupTimer.Interval = 250
        $startupTimer.add_Tick({
            $startupTimer.Stop()
            if ($settings.ChangeOnStart -and -not $settings.Paused -and $history.Count -eq 0) {
                Move-Wallpaper 1 -Automatic
            } elseif ($settings.Quotes -and $settings.QuoteText.Trim()) {
                try {
                    $path = Get-CurrentWallpaperSource
                    if ($path) { Set-DesktopWallpaper $path }
                } catch { Show-Status $_.Exception.Message }
            }
            Queue-EnabledSourceDownloads
            if (-not $AutoStart) { Show-Preferences }
        })
        $startupTimer.Start()
        [Windows.Forms.Application]::Run($appContext)
    } finally {
        $tray.Visible = $false
        if ($startupTimer) { $startupTimer.Dispose() }
        $timer.Dispose()
        $overlayTimer.Dispose()
        $downloadTimer.Dispose()
        $prefetchTimer.Dispose()
        $windowTimer.Dispose()
        $tray.Dispose()
        $menu.Dispose()
        if ($galleryPreview -and $galleryPreview.Image) { $galleryPreview.Image.Dispose() }
        $controlWindow.Dispose()
        $appContext.Dispose()
        if ($download.Worker) { $download.Worker.Dispose() }
    }
} finally {
    if ($showWindowEvent) { $showWindowEvent.Dispose() }
    if ($appIcon) { $appIcon.Dispose() }
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
