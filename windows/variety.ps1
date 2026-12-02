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
$bingDirectory = Join-Path $stateDirectory 'downloads\Bing'
$favoritesDirectory = Join-Path $stateDirectory 'favorites'
$bing = @{ Images = @(); RefreshAfter = [datetime]::MinValue }

function Set-DesktopWallpaper($path) {
    $image = [Drawing.Image]::FromFile($path)
    $temporaryPath = $null
    try {
        $temporaryPath = Join-Path $stateDirectory ('wallpaper-' + [Guid]::NewGuid() + '.bmp')
        $image.Save($temporaryPath, [Drawing.Imaging.ImageFormat]::Bmp)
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
    $controlInterval.SelectedItem = [string]$settings.Minutes
    foreach ($list in @($controlHistory, $controlDownloads)) { $list.Items.Clear() }
    for ($index = $history.Count - 1; $index -ge 0; $index--) {
        [void]$controlHistory.Items.Add([pscustomobject]@{
            Name = [IO.Path]::GetFileName($history[$index]); Path = $history[$index]; Position = $index
        })
    }
    $recent = Get-ChildItem -LiteralPath $bingDirectory -Filter '*.jpg' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 50
    foreach ($file in $recent) {
        [void]$controlDownloads.Items.Add([pscustomobject]@{
            Name = $file.Name; Path = $file.FullName; Position = -1
        })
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
        if (-not $downloadFinished) {
            Start-BingDownload -Automatic:$automatic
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

    foreach ($file in $candidates) {
        try {
            Set-DesktopWallpaper $file
        } catch {
            $lastError = 'Falha ao aplicar a imagem: ' + $_.Exception.Message
            continue
        }

        Add-WallpaperToHistory $file
        return
    }

    if ($lastError) { Show-Status $lastError }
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
        $rotation.Position -eq $download.Position -and
        (-not $download.Automatic -or -not $settings.Paused)) {
        Move-Wallpaper 1 -Automatic:$download.Automatic -DownloadFinished -Preferred $preferred -DownloadError $downloadError
    }
}

function Update-Timer {
    $timer.Stop()
    $timer.Interval = [int]$settings.Minutes * 60000
    if (-not $settings.Paused) { $timer.Start() }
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
    $settings = @{ Source = 'Bing'; Folder = ''; Minutes = 15; Paused = $false }
    $intervals = @(1, 5, 15, 30, 60, 120)
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $saved = Get-Content -LiteralPath $configPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($saved.Folder -is [string]) { $settings.Folder = $saved.Folder }
            if ($settings.Folder -and $saved.Source -ne 'Bing') { $settings.Source = 'Local' }
            if ($saved.Minutes -in $intervals) { $settings.Minutes = [int]$saved.Minutes }
            if ($saved.Paused -is [bool]) { $settings.Paused = $saved.Paused }
        } catch {
            $configError = $_.Exception.Message
        }
    }

    $history = [Collections.Generic.List[string]]::new()
    $rotation = @{ Position = -1; SourceVersion = 0 }
    $download = @{ Worker = $null; Operation = $null }
    $timer = [Windows.Forms.Timer]::new()
    $downloadTimer = [Windows.Forms.Timer]::new()
    $downloadTimer.Interval = 100
    $downloadTimer.add_Tick({ Complete-BingDownload })
    $windowTimer = [Windows.Forms.Timer]::new()
    $windowTimer.Interval = 200
    $windowTimer.add_Tick({ if ($showWindowEvent.WaitOne(0)) { Show-ControlWindow } })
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
                [void][IO.Directory]::CreateDirectory($bingDirectory)
                Invoke-Item -LiteralPath $bingDirectory
            })
            $recent = @(Get-ChildItem -LiteralPath $bingDirectory -Filter '*.jpg' -File -ErrorAction SilentlyContinue |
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
            $downloadTimer.Stop()
            $windowTimer.Stop()
            if ($startupTimer) { $startupTimer.Stop() }
            $tray.Visible = $false
            $appContext.ExitThread()
        })

        $controlWindow.Text = 'Variety'
        $controlWindow.StartPosition = 'CenterScreen'
        $controlWindow.ClientSize = [Drawing.Size]::new(640, 420)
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
        foreach ($action in @($bingItem, $folderItem)) {
            $button = [Windows.Forms.Button]::new()
            $button.Text = $action.Text
            $button.AutoSize = $true
            $button.Tag = $action
            $button.add_Click({ param($sender, $eventArgs) $sender.Tag.PerformClick() })
            $preferencesBar.Controls.Add($button)
        }
        $intervalLabel = [Windows.Forms.Label]::new()
        $intervalLabel.Text = 'Intervalo (min)'
        $intervalLabel.AutoSize = $true
        $intervalLabel.Margin = [Windows.Forms.Padding]::new(12, 7, 0, 0)
        $preferencesBar.Controls.Add($intervalLabel)
        $controlInterval = [Windows.Forms.ComboBox]::new()
        $controlInterval.DropDownStyle = 'DropDownList'
        $controlInterval.Width = 60
        foreach ($minutes in $intervals) { [void]$controlInterval.Items.Add([string]$minutes) }
        $controlInterval.add_SelectionChangeCommitted({
            $intervalMenu.DropDownItems[$controlInterval.SelectedIndex].PerformClick()
        })
        $preferencesBar.Controls.Add($controlInterval)
        $tabs = [Windows.Forms.TabControl]::new()
        $tabs.Dock = 'Fill'
        $layout.Controls.Add($tabs, 0, 4)
        $controlHistory = [Windows.Forms.ListBox]::new()
        $controlDownloads = [Windows.Forms.ListBox]::new()
        $tabs.TabPages.Add('Histórico')
        $tabs.TabPages.Add('Downloads recentes')
        $tabs.TabPages[0].Controls.Add($controlHistory)
        $tabs.TabPages[1].Controls.Add($controlDownloads)
        foreach ($list in @($controlHistory, $controlDownloads)) {
            $list.Dock = 'Fill'
            $list.DisplayMember = 'Name'
            $list.add_DoubleClick({
                param($sender, $eventArgs)
                if ($sender.SelectedItem) { Show-SavedWallpaper $sender.SelectedItem }
            })
        }
        $showWindow = [Windows.Forms.ToolStripMenuItem]::new('Abrir Variety')
        $showWindow.add_Click({ Show-ControlWindow })
        $menu.Items.Insert(0, $showWindow)

        $timer.add_Tick({ Move-Wallpaper 1 -Automatic })
        $tray.Icon = [Drawing.SystemIcons]::Application
        $tray.Text = 'Variety'
        $tray.ContextMenuStrip = $menu
        $tray.add_MouseDoubleClick({
            param($sender, $eventArgs)
            if ($eventArgs.Button -eq [Windows.Forms.MouseButtons]::Left) {
                Show-ControlWindow
            }
        })
        $tray.Visible = $true
        $windowTimer.Start()
        Update-Timer
        Show-ControlWindow
        if ($configError) { Show-Status ('Configurações: ' + $configError) }
        if ($settings.Source -eq 'Bing' -and -not $settings.Paused) {
            $startupTimer = [Windows.Forms.Timer]::new()
            $startupTimer.Interval = 250
            $startupTimer.add_Tick({
                $startupTimer.Stop()
                if ($settings.Source -eq 'Bing' -and -not $settings.Paused -and $history.Count -eq 0) {
                    Move-Wallpaper 1 -Automatic
                }
            })
            $startupTimer.Start()
        }
        [Windows.Forms.Application]::Run($appContext)
    } finally {
        $tray.Visible = $false
        if ($startupTimer) { $startupTimer.Dispose() }
        $timer.Dispose()
        $downloadTimer.Dispose()
        $windowTimer.Dispose()
        $tray.Dispose()
        $menu.Dispose()
        $controlWindow.Dispose()
        $appContext.Dispose()
        if ($download.Worker) { $download.Worker.Dispose() }
    }
} finally {
    if ($showWindowEvent) { $showWindowEvent.Dispose() }
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
