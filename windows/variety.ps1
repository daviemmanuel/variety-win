# SPDX-License-Identifier: GPL-3.0-only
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
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SystemParametersInfo(uint action, uint parameter, string path, uint flags);
}
"@

$stateDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Variety'
$configPath = Join-Path $stateDirectory 'windows.json'
$downloadsDirectory = Join-Path $stateDirectory 'downloads'
$bingDirectory = Join-Path $downloadsDirectory 'Bing'
$favoritesDirectory = Join-Path $stateDirectory 'favorites'
$bing = @{ Images = @(); RefreshAfter = [datetime]::MinValue }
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
    SlideSeconds = 5; SlideSource = 'Downloads'; Landscape = $false; MinimumSize = $false
    SingleClick = $false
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
        $fontSize = [Math]::Max(10, $canvas.Width / 49)
        $font = [Drawing.Font]::new('Segoe UI', [single]$fontSize, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
        try {
            $margin = [single]($canvas.Width * 0.04)
            $width = [single]($canvas.Width - 2 * $margin)
            if ($settings.Clock) {
                $now = Get-Date
                $clockText = $now.ToString('HH:mm') + '  ' + $now.ToString('d')
                $size = $graphics.MeasureString($clockText, $font)
                $graphics.FillRectangle($backdrop, $margin, $margin, $size.Width + 18, $size.Height + 12)
                $graphics.DrawString($clockText, $font, [Drawing.Brushes]::White, $margin + 9, $margin + 6)
            }
            if ($settings.Quotes) {
                $quote = $settings.QuoteText
                if (-not $quote) {
                    if (-not $rotation.Quote) {
                        $quoteFile = Join-Path $PSScriptRoot '..\variety\plugins\builtin\quotes\quotes.txt'
                        if (Test-Path -LiteralPath $quoteFile) {
                            $quotes = (Get-Content -LiteralPath $quoteFile -Raw -Encoding UTF8) -split '(?m)^\.[ \t\r]*\n'
                            $rotation.Quote = $quotes | ForEach-Object { $_.Trim() } |
                                Where-Object { $_.Length -gt 0 -and $_.Length -le 220 } | Get-Random
                        }
                    }
                    $quote = $rotation.Quote
                }
                if ($quote) {
                    $size = $graphics.MeasureString($quote, $font, [int]($width - 18))
                    $height = [single]($size.Height + 12)
                    $top = [single][Math]::Max(0, $canvas.Height - $margin - $height)
                    $graphics.FillRectangle($backdrop, $margin, $top, $width, $height)
                    $area = [Drawing.RectangleF]::new($margin + 9, $top + 6, $width - 18, $height - 12)
                    $graphics.DrawString($quote, $font, [Drawing.Brushes]::White, $area)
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
    $sourceLabel.Text = if ($settings.Source -eq 'Bing') { 'Fonte: Bing - Foto do dia' }
        else { 'Fonte: ' + $settings.Folder }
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

function Show-Preferences {
    if ($rotation.PreferencesOpen) {
        $rotation.PreferencesDialog.Activate()
        return
    }
    $rotation.PreferencesOpen = $true
    $dialog = [Windows.Forms.Form]::new()
    $rotation.PreferencesDialog = $dialog
    try {
        $dialog.Text = 'Preferências do Variety'
        $dialog.StartPosition = 'CenterScreen'
        $dialog.ClientSize = [Drawing.Size]::new(780, 470)
        $dialog.FormBorderStyle = 'FixedDialog'
        $dialog.MaximizeBox = $false
        $dialog.MinimizeBox = $false
        $pages = [Windows.Forms.TabControl]::new()
        $pages.SetBounds(12, 12, 756, 399)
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
        $rotationGroup.SetBounds(12, 12, 724, 93)
        $general.Controls.Add($rotationGroup)
        $automatic = [Windows.Forms.CheckBox]::new()
        $automatic.Text = 'Trocar a cada'
        $automatic.Checked = -not $settings.Paused
        $automatic.SetBounds(12, 26, 120, 24)
        $rotationGroup.Controls.Add($automatic)
        $interval = [Windows.Forms.ComboBox]::new()
        $interval.DropDownStyle = 'DropDownList'
        $interval.SetBounds(136, 26, 105, 24)
        foreach ($minutes in $intervals) { [void]$interval.Items.Add("$minutes min") }
        $interval.SelectedIndex = [array]::IndexOf($intervals, $settings.Minutes)
        $rotationGroup.Controls.Add($interval)
        $changeOnStart = [Windows.Forms.CheckBox]::new()
        $changeOnStart.Text = 'Trocar papel de parede ao iniciar'
        $changeOnStart.Checked = $settings.ChangeOnStart
        $changeOnStart.SetBounds(12, 55, 280, 24)
        $rotationGroup.Controls.Add($changeOnStart)
        $internet = [Windows.Forms.CheckBox]::new()
        $internet.Text = 'Usar acesso à internet'
        $internet.Checked = $settings.UseInternet
        $internet.SetBounds(536, 26, 178, 24)
        $rotationGroup.Controls.Add($internet)

        $sourceGroup = [Windows.Forms.GroupBox]::new()
        $sourceGroup.Text = 'Imagens'
        $sourceGroup.SetBounds(12, 115, 724, 174)
        $general.Controls.Add($sourceGroup)
        $draft = @{ Source = $settings.Source; Folder = $settings.Folder }
        $sourceList = [Windows.Forms.ListView]::new()
        $sourceList.View = 'Details'
        $sourceList.FullRowSelect = $true
        $sourceList.HideSelection = $false
        $sourceList.MultiSelect = $false
        $sourceList.SetBounds(12, 23, 552, 135)
        [void]$sourceList.Columns.Add('Ativa', 65)
        [void]$sourceList.Columns.Add('Tipo', 102)
        [void]$sourceList.Columns.Add('Localização', 368)
        $bingRow = $sourceList.Items.Add(''); $bingRow.Tag = 'Bing'
        [void]$bingRow.SubItems.Add('Bing')
        [void]$bingRow.SubItems.Add('Foto do dia do Bing')
        $localRow = $sourceList.Items.Add(''); $localRow.Tag = 'Local'
        [void]$localRow.SubItems.Add('Pasta local')
        [void]$localRow.SubItems.Add($draft.Folder)
        $updateSourceRows = {
            foreach ($row in $sourceList.Items) {
                $row.Text = if ($row.Tag -eq $draft.Source) { 'Sim' } else { '' }
            }
        }
        & $updateSourceRows
        $sourceGroup.Controls.Add($sourceList)
        $browse = [Windows.Forms.Button]::new()
        $browse.Text = 'Escolher pasta...'
        $browse.SetBounds(576, 23, 136, 29)
        $browse.add_Click({
            $picker = [Windows.Forms.FolderBrowserDialog]::new()
            try {
                $picker.SelectedPath = $draft.Folder
                if ($picker.ShowDialog($dialog) -eq 'OK') {
                    $draft.Folder = $picker.SelectedPath
                    $localRow.SubItems[2].Text = $draft.Folder
                    $draft.Source = 'Local'
                    & $updateSourceRows
                }
            } finally { $picker.Dispose() }
        })
        $sourceGroup.Controls.Add($browse)
        $openSource = [Windows.Forms.Button]::new()
        $openSource.Text = 'Abrir pasta'
        $openSource.SetBounds(576, 59, 136, 29)
        $openSource.add_Click({
            $path = if ($sourceList.SelectedItems.Count -gt 0 -and $sourceList.SelectedItems[0].Tag -eq 'Local') {
                $draft.Folder
            } else {
                [void][IO.Directory]::CreateDirectory($bingDirectory)
                $bingDirectory
            }
            if ([IO.Directory]::Exists($path)) { Invoke-Item -LiteralPath $path }
        })
        $sourceGroup.Controls.Add($openSource)
        $useSource = [Windows.Forms.Button]::new()
        $useSource.Text = 'Usar fonte'
        $useSource.SetBounds(576, 95, 136, 29)
        $useSource.Enabled = $false
        $sourceList.add_SelectedIndexChanged({ $useSource.Enabled = $sourceList.SelectedItems.Count -eq 1 })
        $useSource.add_Click({
            if ($sourceList.SelectedItems.Count -eq 0) { return }
            $selected = $sourceList.SelectedItems[0]
            if ($selected.Tag -eq 'Local' -and -not [IO.Directory]::Exists($draft.Folder)) {
                $browse.PerformClick()
                return
            }
            $draft.Source = $selected.Tag
            & $updateSourceRows
        })
        $sourceList.add_DoubleClick({ $useSource.PerformClick() })
        $sourceGroup.Controls.Add($useSource)
        $favoriteLocation = [Windows.Forms.TextBox]::new()
        $favoriteLocation.ReadOnly = $true
        $favoriteLocation.Text = $favoritesDirectory
        $favoriteLocation.SetBounds(12, 23, 700, 24)
        $favoriteGroup = [Windows.Forms.GroupBox]::new()
        $favoriteGroup.Text = 'Pasta de favoritos'
        $favoriteGroup.SetBounds(12, 299, 724, 57)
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
        $save.SetBounds(584, 425, 86, 30)
        $save.add_Click({
            if ($draft.Source -eq 'Local' -and -not [IO.Directory]::Exists($draft.Folder)) {
                [void][Windows.Forms.MessageBox]::Show($dialog, 'Escolha uma pasta de imagens.', 'Variety')
                return
            }
            $dialog.DialogResult = 'OK'
        })
        $cancel = [Windows.Forms.Button]::new()
        $cancel.Text = 'Cancelar'
        $cancel.SetBounds(682, 425, 86, 30)
        $cancel.DialogResult = 'Cancel'
        $dialog.Controls.AddRange(@($save, $cancel))
        $dialog.AcceptButton = $save
        $dialog.CancelButton = $cancel
        if ($dialog.ShowDialog($controlWindow) -eq 'OK') {
            $source = $draft.Source
            $sourceChanged = $settings.Source -ne $source -or
                ($source -eq 'Local' -and $settings.Folder -ne $draft.Folder)
            $settings.Folder = $draft.Folder
            $settings.ChangeOnStart = $changeOnStart.Checked
            $settings.UseInternet = $internet.Checked
            $settings.Paused = -not $automatic.Checked
            $settings.Minutes = $intervals[$interval.SelectedIndex]
            $renderChanged = $settings.DisplayMode -ne $displayMode.SelectedItem -or
                $settings.Clock -ne $clockEnabled.Checked -or
                $settings.Quotes -ne $quoteEnabled.Checked -or $settings.QuoteText -ne $quoteText.Text
            $settings.DisplayMode = $displayMode.SelectedItem
            $settings.Clock = $clockEnabled.Checked
            $settings.Quotes = $quoteEnabled.Checked
            $settings.QuoteText = $quoteText.Text
            $settings.SlideSource = $slideSource.SelectedItem
            $settings.SlideSeconds = [int]$slideSeconds.Value
            $settings.Landscape = $landscape.Checked
            $settings.MinimumSize = $minimum.Checked
            $settings.SingleClick = $singleClick.Checked
            foreach ($option in $intervalMenu.DropDownItems) { $option.Checked = $option.Tag -eq $settings.Minutes }
            if ($sourceChanged) { Set-ImageSource $source }
            else {
                Save-Settings
                Update-Timer
                if ($renderChanged -and $rotation.Position -ge 0) {
                    try { Set-DesktopWallpaper $history[$rotation.Position] }
                    catch { Show-Status $_.Exception.Message }
                }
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

function Get-BingWallpaper {
    [void][IO.Directory]::CreateDirectory($bingDirectory)
    if ([datetime]::UtcNow -ge $bing.RefreshAfter) {
        $bing.RefreshAfter = [datetime]::UtcNow.AddMinutes(5)
        $archive = Invoke-RestMethod -Uri 'https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=pt-BR' -TimeoutSec 10 -ErrorAction Stop
        $bing.Images = @($archive.images | Where-Object {
            $_.wp -and $_.url -match '^/th\?id=OHR\.' -and $_.startdate -match '^\d{8}$'
        })
        if ($bing.Images.Count -eq 0) { throw 'O Bing não retornou imagens.' }
        $bing.RefreshAfter = [datetime]::UtcNow.AddHours(1)
    }
    foreach ($item in $bing.Images) {
        $path = Join-Path $bingDirectory ($item.startdate + '.jpg')
        if ([IO.File]::Exists($path)) { continue }
        $partial = "$path.part"
        try {
            Invoke-WebRequest -Uri ('https://www.bing.com' + $item.url) -UseBasicParsing -OutFile $partial -TimeoutSec 15 -ErrorAction Stop
            $image = [Drawing.Image]::FromFile($partial)
            $image.Dispose()
            [IO.File]::Move($partial, $path)
            return $path
        } finally {
            if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
        }
    }
}

function Move-Wallpaper(
    [int]$direction, [switch]$automatic, [switch]$downloadFinished,
    [string]$preferred, [string]$downloadError
) {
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

    $folderPath = $settings.Folder
    if ($settings.Source -eq 'Bing') {
        $folderPath = $bingDirectory
        if (-not $downloadFinished -and $settings.UseInternet) {
            Start-BingDownload -Automatic:$automatic
            return
        }
        if (-not $settings.UseInternet -and -not [IO.Directory]::Exists($folderPath)) {
            if (-not $automatic) { Show-Status 'Nenhuma imagem do Bing foi baixada ainda.' }
            return
        }
        $lastError = $downloadError
    }
    try {
        $files = @(Get-ChildItem -LiteralPath $folderPath -File -Recurse -ErrorAction Stop |
            Where-Object Extension -in '.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tiff', '.tif' |
            Select-Object -ExpandProperty FullName)
    } catch {
        if ($lastError) { Show-Status $lastError }
        else { Show-Status ('Pasta de imagens: ' + $_.Exception.Message) }
        return
    }

    $current = if ($rotation.Position -ge 0) { $history[$rotation.Position] }
    $candidates = @($files | Where-Object { $_ -ne $current -and $_ -ne $preferred })
    if ($candidates.Count -gt 1) {
        $candidates = @($candidates | Get-Random -Count $candidates.Count)
    }
    if ($preferred) { $candidates = @($preferred) + $candidates }

    $filtered = $false
    foreach ($file in $candidates) {
        try {
            if (-not (Test-WallpaperFilter $file)) {
                $filtered = $true
                continue
            }
            $rotation.Quote = $null
            Set-DesktopWallpaper $file
        } catch {
            $lastError = 'Falha ao aplicar a imagem: ' + $_.Exception.Message
            continue
        }

        Add-WallpaperToHistory $file
        return
    }

    if ($lastError) { Show-Status $lastError }
    elseif ($filtered) { if (-not $automatic) { Show-Status 'Nenhuma imagem atende aos filtros selecionados.' } }
    elseif ($files.Count -eq 0) { Show-Status 'Nenhuma imagem compatível na pasta selecionada.' }
    elseif (-not $automatic) { Show-Status 'A única imagem da pasta já está em uso.' }
}

function Start-BingDownload([switch]$automatic) {
    if ($download.Worker) { return }

    $worker = [Management.Automation.PowerShell]::Create()
    try {
        [void]$worker.AddScript(
            'param($bingDirectory, $bing)' + [Environment]::NewLine +
            (Get-Command Get-BingWallpaper).Definition
        ).AddArgument($bingDirectory).AddArgument($bing)
        $download.Operation = $worker.BeginInvoke()
        $download.Automatic = $automatic.IsPresent
        $download.SourceVersion = $rotation.SourceVersion
        $download.Position = $rotation.Position
        $download.Worker = $worker
        $downloadTimer.Start()
    } catch {
        $worker.Dispose()
        Move-Wallpaper 1 -Automatic:$automatic -DownloadFinished -DownloadError ('Download do Bing: ' + $_.Exception.Message)
    }
}

function Complete-BingDownload {
    if (-not $download.Operation.IsCompleted) { return }

    $downloadTimer.Stop()
    $preferred = ''
    $downloadError = ''
    try {
        $result = $download.Worker.EndInvoke($download.Operation)
        if ($result.Count -gt 0) { $preferred = [string]$result[0] }
        if ($download.Worker.HadErrors) { throw $download.Worker.Streams.Error[0] }
    } catch {
        $downloadError = 'Download do Bing: ' + $_.Exception.Message
    } finally {
        $download.Worker.Dispose()
        $download.Worker = $null
        $download.Operation = $null
    }

    if ($rotation.SourceVersion -eq $download.SourceVersion -and
        $rotation.Position -eq $download.Position -and $settings.UseInternet -and
        (-not $download.Automatic -or -not $settings.Paused)) {
        Move-Wallpaper 1 -Automatic:$download.Automatic -DownloadFinished -Preferred $preferred -DownloadError $downloadError
    }
}

function Update-Timer {
    $timer.Stop()
    $timer.Interval = [int]$settings.Minutes * 60000
    if (-not $settings.Paused) { $timer.Start() }
    $clockTimer.Enabled = $settings.Clock
    $pauseItem.Checked = $settings.Paused
    $pauseItem.Text = if ($settings.Paused) { 'Retomar trocas' } else { 'Pausar trocas' }
    Update-ControlWindow
}

function Set-ImageSource($source) {
    $settings.Source = $source
    $bingItem.Checked = $source -eq 'Bing'
    $folderItem.Checked = $source -eq 'Local'
    $history.Clear()
    $rotation.Position = -1
    $rotation.SourceVersion++
    Save-Settings
    Move-Wallpaper 1
    Update-Timer
}

function Select-ImageFolder {
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = 'Selecione a pasta de imagens'
        $dialog.ShowNewFolderButton = $false
        if ($settings.Folder) { $dialog.SelectedPath = $settings.Folder }
        if ($dialog.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) {
            $settings.Folder = $dialog.SelectedPath
            Set-ImageSource Local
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
    [void][IO.Directory]::CreateDirectory($stateDirectory)
    $settings = @{
        Source = 'Bing'; Folder = ''; Minutes = 15; Paused = $false
        ChangeOnStart = $true; UseInternet = $true
    }
    foreach ($key in $extraDefaults.Keys) { $settings[$key] = $extraDefaults[$key] }
    $intervals = @(1, 5, 15, 30, 60, 120)
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $saved = Get-Content -LiteralPath $configPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($saved.Folder -is [string]) { $settings.Folder = $saved.Folder }
            if ($settings.Folder -and $saved.Source -ne 'Bing') { $settings.Source = 'Local' }
            if ($saved.Minutes -in $intervals) { $settings.Minutes = [int]$saved.Minutes }
            if ($saved.Paused -is [bool]) { $settings.Paused = $saved.Paused }
            if ($saved.ChangeOnStart -is [bool]) { $settings.ChangeOnStart = $saved.ChangeOnStart }
            elseif ($settings.Source -eq 'Local') { $settings.ChangeOnStart = $false }
            if ($saved.UseInternet -is [bool]) { $settings.UseInternet = $saved.UseInternet }
            foreach ($key in @('Quotes', 'Clock', 'Landscape', 'MinimumSize', 'SingleClick')) {
                if ($saved.$key -is [bool]) { $settings[$key] = $saved.$key }
            }
            if ($saved.QuoteText -is [string] -and $saved.QuoteText.Length -le 220) { $settings.QuoteText = $saved.QuoteText }
            if ($saved.DisplayMode -and $displayModes.Contains($saved.DisplayMode)) { $settings.DisplayMode = $saved.DisplayMode }
            if ($saved.SlideSource -in 'Downloads', 'Favoritos', 'Pasta local') { $settings.SlideSource = $saved.SlideSource }
            if ($saved.SlideSeconds -is [int] -and $saved.SlideSeconds -in (1..300)) { $settings.SlideSeconds = $saved.SlideSeconds }
        } catch {
            $configError = $_.Exception.Message
        }
    }

    $history = [Collections.Generic.List[string]]::new()
    $rotation = @{ Position = -1; SourceVersion = 0 }
    $download = @{ Worker = $null; Operation = $null }
    $timer = [Windows.Forms.Timer]::new()
    $clockTimer = [Windows.Forms.Timer]::new()
    $clockTimer.Interval = 1000
    $clockTimer.add_Tick({
        if ($rotation.Position -lt 0) { return }
        $minute = (Get-Date).ToString('yyyyMMddHHmm')
        if ($rotation.LastClockMinute -eq $minute) { return }
        $rotation.LastClockMinute = $minute
        try { Set-DesktopWallpaper $history[$rotation.Position] }
        catch { Show-Status ('Relógio: ' + $_.Exception.Message) }
    })
    $downloadTimer = [Windows.Forms.Timer]::new()
    $downloadTimer.Interval = 100
    $downloadTimer.add_Tick({ Complete-BingDownload })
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
        $bingItem = $sources.DropDownItems.Add('Bing - Foto do dia')
        $bingItem.Checked = $settings.Source -eq 'Bing'
        $bingItem.add_Click({ if ($settings.Source -ne 'Bing') { Set-ImageSource Bing } })
        $folderItem = $sources.DropDownItems.Add('Escolher pasta local...')
        $folderItem.Checked = $settings.Source -eq 'Local'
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
            $clockTimer.Stop()
            $downloadTimer.Stop()
            $windowTimer.Stop()
            if ($startupTimer) { $startupTimer.Stop() }
            $tray.Visible = $false
            if ($rotation.PreferencesDialog) { $rotation.PreferencesDialog.Close() }
            $appContext.ExitThread()
        })

        $controlWindow.Text = 'Variety'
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
        $tray.Icon = [Drawing.SystemIcons]::Application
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
        if ($configError) { Show-Status ('Configurações: ' + $configError) }
        $startupTimer = [Windows.Forms.Timer]::new()
        $startupTimer.Interval = 250
        $startupTimer.add_Tick({
            $startupTimer.Stop()
            if ($settings.ChangeOnStart -and -not $settings.Paused -and $history.Count -eq 0) {
                Move-Wallpaper 1 -Automatic
            }
            Show-Preferences
        })
        $startupTimer.Start()
        [Windows.Forms.Application]::Run($appContext)
    } finally {
        $tray.Visible = $false
        if ($startupTimer) { $startupTimer.Dispose() }
        $timer.Dispose()
        $clockTimer.Dispose()
        $downloadTimer.Dispose()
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
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
