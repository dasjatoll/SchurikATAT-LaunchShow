<#
.SYNOPSIS
    SchurikATAT Theme - One Half Dark / Light Farbschema, WPF/XAML-Template
    und CLI-Styling-Helfer fuer Show und Launcher.
.NOTES
- Farbschema: One Half Dark (#282C34 / #DCDFE4 / #61AFEF / #98C379 / #E5C07B / #E06C75 / #C678DD / #56B6C2).
- Oben (Row 0): Kompakte Leisten fuer Repositories links und Aktionen/Optionen rechts inkl. Fortschrittsbalken.
- Unten (Row 1): Grosse Repo-Liste links und grosser Log-/History-Bereich rechts.
- Nur die Log-Ansicht (TxtLog) hat eine kleinere Schriftgroesse (FontSize="10.5").
- Keine Tooltips.
#>

[CmdletBinding()]
param(
  [string]$BaseDir = "C:\gamemode\claude-theft-auto-mods\launcher\clones",
  [switch]$LightMode,
  [string[]]$RequiredControls
)

# --- Farb-Themes (One Half Dark als Standard) ---
if ($LightMode) {
  $script:Theme = @{
    BgWindow="#F0F2F5"; BgPanel="#FFFFFF"; BgInput="#F8FAFC"; BgLog="#282C34"
    BgHeader="#E4E7EC"; BgHover="#EEF2F6"; BgSelected="#DCEBFA"; BgActiveRepo="#E3F2FD"
    FgPrimary="#282C34"; FgSecondary="#5A6374"; FgLog="#DCDFE4"; FgMuted="#7B8494"
    Border="#CBD2D9"; Accent="#61AFEF"; AccentHover="#4A9BE0"
    ButtonBg="#E4E7EC"; ButtonFg="#282C34"; HeaderBg="#E4E7EC"
    BadgeBgUnknown="#E4E7EC"; BadgeFgUnknown="#5A6374"
    BadgeBgOk="#E2F3E4"; BadgeFgOk="#2E7D32"
    BadgeBgPull="#E0F0FC"; BadgeFgPull="#1976D2"
    BadgeBgPush="#FCE4E6"; BadgeFgPush="#C62828"
    BadgeBgDirty="#FDF3DC"; BadgeFgDirty="#B27800"
    TypeBadgeBg="#EDF2F7"; TypeBadgeFg="#3B4252"
    LogOk="#98C379"; LogInfo="#56B6C2"; LogWarn="#E5C07B"
    LogErr="#E06C75"; LogCmd="#61AFEF"; LogAsk="#E5C07B"
    LogAns="#98C379"; LogHost="#5A6374"; LogCfg="#C678DD"
  }
} else {
  $script:Theme = @{
    BgWindow="#282C34"; BgPanel="#21252B"; BgInput="#2C313A"; BgLog="#282C34"
    BgHeader="#21252B"; BgHover="#2C313A"; BgSelected="#323846"; BgActiveRepo="#243B4E"
    FgPrimary="#DCDFE4"; FgSecondary="#5A6374"; FgLog="#DCDFE4"; FgMuted="#7F8796"
    Border="#3E4451"; Accent="#528BFF"; AccentHover="#61AFEF"
    ButtonBg="#2C313A"; ButtonFg="#DCDFE4"; HeaderBg="#21252B"
    BadgeBgUnknown="#2C313A"; BadgeFgUnknown="#5A6374"
    BadgeBgOk="#243829"; BadgeFgOk="#98C379"
    BadgeBgPull="#1F3447"; BadgeFgPull="#61AFEF"
    BadgeBgPush="#442429"; BadgeFgPush="#E06C75"
    BadgeBgDirty="#3E3523"; BadgeFgDirty="#E5C07B"
    TypeBadgeBg="#2C313A"; TypeBadgeFg="#C678DD"
    LogOk="#98C379"; LogInfo="#56B6C2"; LogWarn="#E5C07B"
    LogErr="#E06C75"; LogCmd="#61AFEF"; LogAsk="#E5C07B"
    LogAns="#98C379"; LogHost="#5A6374"; LogCfg="#C678DD"
  }
}

$script:BrushCache = @{}

function Get-ThemeBrush {
  param([Parameter(Mandatory)][string]$HexOrKey)
  if ([string]::IsNullOrWhiteSpace($HexOrKey)) { return $null }
  $hex = if ($script:Theme -and $script:Theme.ContainsKey($HexOrKey)) {
    [string]$script:Theme[$HexOrKey]
  } else {
    $HexOrKey
  }
  if ($script:BrushCache.ContainsKey($hex)) {
    return $script:BrushCache[$hex]
  }
  $brush = [System.Windows.Media.Brush](New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
  if ($brush.CanFreeze) { $brush.Freeze() }
  $script:BrushCache[$hex] = $brush
  return $brush
}

# --- CLI / Launcher Eye-Candy Helfer ---
function Write-SectionLine {
  param(
    [int]$Width = 72,
    [ConsoleColor]$Color = [ConsoleColor]::DarkGray,
    [string]$Char = "-"
  )
  Write-Host ("  " + ($Char * [Math]::Max(10, $Width))) -ForegroundColor $Color
}

function Show-LauncherBanner {
  param(
    [string]$RunId = "",
    [string]$BaseDir = "",
    [string]$Profile = "release",
    [int]$RepoCount = -1,
    [string]$GameExe = "",
    [string]$LastRunId = ""
  )
  Write-Host ""
  Write-SectionLine -Width 72 -Color DarkCyan -Char "="
  $title = "  SCHURIKATAT LAUNCHER"
  $meta  = @()
  if (-not [string]::IsNullOrWhiteSpace($Profile)) { $meta += "Profil: $Profile" }
  if (-not [string]::IsNullOrWhiteSpace($RunId))   { $meta += "Run: $RunId" }
  if ($meta.Count -gt 0) {
    Write-Host ("{0,-32}  {1}" -f $title, ($meta -join " | ")) -ForegroundColor Cyan
  } else {
    Write-Host $title -ForegroundColor Cyan
  }
  Write-SectionLine -Width 72 -Color DarkGray -Char "-"
  if (-not [string]::IsNullOrWhiteSpace($BaseDir)) {
    Write-Host ("  Repos-Basis : {0}" -f $BaseDir) -ForegroundColor Gray
  }
  if ($RepoCount -ge 0) {
    $exeState = if ([string]::IsNullOrWhiteSpace($GameExe)) { "n/a" }
                elseif (Test-Path -LiteralPath $GameExe) { "OK" }
                else { "FEHLT" }
    $exeColor = if ($exeState -eq "OK") { "Green" } elseif ($exeState -eq "FEHLT") { "DarkYellow" } else { "DarkGray" }
    Write-Host -NoNewline ("  Erkannt     : {0} Repo(s)  |  GameExe: " -f $RepoCount) -ForegroundColor Gray
    Write-Host -NoNewline $exeState -ForegroundColor $exeColor
    if (-not [string]::IsNullOrWhiteSpace($LastRunId)) {
      Write-Host ("  |  Letzter Run: {0}" -f $LastRunId) -ForegroundColor DarkCyan
    } else {
      Write-Host ""
    }
  }
  Write-SectionLine -Width 72 -Color DarkGray -Char "-"
}

function Get-RepoBuildBadge {
  param($Repo)
  $parts = @()
  if ($Repo.HasTargetRelease)  { $parts += "R" }
  if ($Repo.HasTargetLauncher) { $parts += "L" }
  if ($Repo.HasTargetDiag)     { $parts += "D" }
  if ($parts.Count -eq 0) {
    return @{ Tag = "[ -- ]"; Color = [ConsoleColor]::DarkGray }
  }
  return @{
    Tag   = ("[{0,-4}]" -f ($parts -join "/"))
    Color = [ConsoleColor]::Green
  }
}

# --- XAML-Template ---
$script:XamlTemplate = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SchurikATAT Showboard" Height="920" Width="1480"
        WindowStartupLocation="CenterScreen"
        Background="{{BgWindow}}">
  <Window.Resources>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="FontFamily" Value="Consolas"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="{{ButtonBg}}"/>
      <Setter Property="Foreground" Value="{{ButtonFg}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="9,4"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="3" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{{AccentHover}}"/>
                <Setter Property="Foreground" Value="#282C34"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{{Accent}}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Padding" Value="4,2"/>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="Padding" Value="6,3"/>
      <Setter Property="FontFamily" Value="Consolas"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Padding" Value="4,3"/>
      <Setter Property="CaretBrush" Value="{{Accent}}"/>
    </Style>
    <Style TargetType="ListBox">
      <Setter Property="Background" Value="{{BgPanel}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="Padding" Value="4,2"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="ItemBd" Background="{TemplateBinding Background}"
                    BorderBrush="Transparent" BorderThickness="1"
                    CornerRadius="3" Padding="{TemplateBinding Padding}" Margin="0,1,0,1">
              <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="ItemBd" Property="Background" Value="{{BgHover}}"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="ItemBd" Property="Background" Value="{{BgSelected}}"/>
                <Setter TargetName="ItemBd" Property="BorderBrush" Value="{{Accent}}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{Accent}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
  </Window.Resources>

  <Grid Margin="8" Background="{{BgWindow}}">
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="460"/>
      <ColumnDefinition Width="8"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>

    <!-- Bereich 1 oben links: Kompakte Repo-Steuerleiste -->
    <Border Grid.Row="0" Grid.Column="0" Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="4" Padding="8">
      <StackPanel>
        <DockPanel LastChildFill="True">
          <TextBlock Text="Repositories" FontWeight="Bold" FontSize="13" Foreground="{{LogCmd}}" VerticalAlignment="Center" DockPanel.Dock="Left" Margin="0,0,10,0"/>
          <TextBlock x:Name="TxtBaseDir" FontSize="11" Foreground="{{FgSecondary}}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
        </DockPanel>

        <WrapPanel Margin="0,6,0,0">
          <Button x:Name="BtnReload" Content="Neu laden"/>
          <Button x:Name="BtnDoctor" Content="Doctor" Margin="5,0,0,0"/>
          <Button x:Name="BtnUpdates" Content="Updates pruefen" Margin="5,0,0,0"/>
          <Button x:Name="BtnSelectAll" Content="Alle an" Margin="8,0,0,0"/>
          <Button x:Name="BtnSelectNone" Content="Alle ab" Margin="5,0,0,0"/>
        </WrapPanel>

        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBox x:Name="TxtRepoFilter" Grid.Column="0" Margin="0,0,8,0"/>
          <TextBlock x:Name="TxtSelectedCount" Grid.Column="1" Text="Ausgewaehlt: 0" FontSize="11" Foreground="{{LogOk}}" VerticalAlignment="Center"/>
        </Grid>

        <WrapPanel Margin="0,6,0,0">
          <TextBlock Text="Legende:" FontSize="10" Foreground="{{FgSecondary}}" VerticalAlignment="Center" Margin="0,0,6,0"/>
          <Border Background="{{BadgeBgUnknown}}" CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="?"  Foreground="{{BadgeFgUnknown}}" FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgOk}}"      CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="OK" Foreground="{{BadgeFgOk}}"      FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgPull}}"    CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="vN" Foreground="{{BadgeFgPull}}"    FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgPush}}"    CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="^N" Foreground="{{BadgeFgPush}}"    FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgDirty}}"   CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="*"  Foreground="{{BadgeFgDirty}}"   FontWeight="Bold" FontSize="10"/></Border>
        </WrapPanel>
      </StackPanel>
    </Border>

    <!-- Bereich 3 unten links: Grosse Repo-Liste -->
    <ListBox Grid.Row="1" Grid.Column="0" x:Name="LstRepos" Margin="0,6,0,0">
      <ListBox.ItemTemplate>
        <DataTemplate>
          <Border x:Name="RowCard" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="3" Padding="3,2">
            <Grid Margin="1">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>

              <Border Grid.Column="0"
                      Background="{Binding BadgeBg, FallbackValue=#2C313A}"
                      CornerRadius="9" Padding="7,2" MinWidth="48"
                      VerticalAlignment="Top" Margin="0,1,8,0">
                <TextBlock Text="{Binding BadgeText, FallbackValue=?}"
                           Foreground="{Binding BadgeFg, FallbackValue=#5A6374}"
                           FontWeight="Bold" FontSize="11"
                           HorizontalAlignment="Center"/>
              </Border>

              <CheckBox Grid.Column="1" IsChecked="{Binding IsSelected, Mode=TwoWay}"
                        VerticalAlignment="Top" Margin="0,3,6,0"/>

              <StackPanel Grid.Column="2" Margin="2,0,0,0">
                <DockPanel LastChildFill="True">
                  <Border DockPanel.Dock="Right" Background="{{TypeBadgeBg}}" CornerRadius="4" Padding="6,1" Margin="6,0,0,0" VerticalAlignment="Center">
                    <TextBlock Text="{Binding RepoType, FallbackValue='Standard'}" FontSize="10" Foreground="{{TypeBadgeFg}}" FontWeight="SemiBold"/>
                  </Border>
                  <TextBlock Text="{Binding Name, FallbackValue='(leer)'}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                </DockPanel>
                <TextBlock Text="{Binding TargetStatus, FallbackValue=''}" FontSize="10" Foreground="{{FgSecondary}}" Margin="0,1,0,0"/>
              </StackPanel>
            </Grid>
          </Border>
          <DataTemplate.Triggers>
            <DataTrigger Binding="{Binding IsActive}" Value="True">
              <Setter TargetName="RowCard" Property="Background" Value="{{BgActiveRepo}}"/>
              <Setter TargetName="RowCard" Property="BorderBrush" Value="{{LogInfo}}"/>
            </DataTrigger>
          </DataTemplate.Triggers>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>

    <!-- Bereich 2 oben rechts: Kompakte Aktions- & Optionsleiste inkl. Fortschritt -->
    <Border Grid.Row="0" Grid.Column="2" Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="4" Padding="8">
      <StackPanel>
        <DockPanel LastChildFill="True">
          <StackPanel Orientation="Horizontal" DockPanel.Dock="Right" VerticalAlignment="Center">
            <Border Background="{{BadgeBgDirty}}" CornerRadius="8" Padding="7,1" Margin="0,0,6,0">
              <TextBlock x:Name="TxtWarnCount" Text="Warn: 0" FontSize="10" FontWeight="Bold" Foreground="{{LogWarn}}"/>
            </Border>
            <Border Background="{{BadgeBgPush}}" CornerRadius="8" Padding="7,1">
              <TextBlock x:Name="TxtErrCount" Text="Err: 0" FontSize="10" FontWeight="Bold" Foreground="{{LogErr}}"/>
            </Border>
          </StackPanel>
          <TextBlock Text="Aktionen &amp; Optionen" FontWeight="Bold" FontSize="13" Foreground="{{LogCfg}}" VerticalAlignment="Center"/>
        </DockPanel>

        <WrapPanel Margin="0,6,0,0">
          <TextBlock Text="Profil:" VerticalAlignment="Center" Margin="0,0,5,0"/>
          <ComboBox x:Name="CmbProfile" Width="105" SelectedIndex="0">
            <ComboBoxItem Content="release"/>
            <ComboBoxItem Content="diag"/>
          </ComboBox>
          <TextBlock Text="Aktion:" VerticalAlignment="Center" Margin="12,0,5,0"/>
          <ComboBox x:Name="CmbAction" Width="125" SelectedIndex="0">
            <ComboBoxItem Content="Play"/>
            <ComboBoxItem Content="LaunchGui"/>
            <ComboBoxItem Content="Nur bauen"/>
          </ComboBox>
          <CheckBox x:Name="ChkWhatIf" Content="WhatIf" Foreground="{{LogWarn}}" Margin="14,0,0,0"/>
          <CheckBox x:Name="ChkBuild" Content="Build" IsChecked="True" Margin="12,0,0,0"/>
          <CheckBox x:Name="ChkShaders" Content="Shaders" Margin="12,0,0,0"/>
          <CheckBox x:Name="ChkWarmAll" Content="WarmAll" Margin="12,0,0,0"/>
          <CheckBox x:Name="ChkCopy" Content="Copy" IsChecked="True" Margin="12,0,0,0"/>
        </WrapPanel>

        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="Extra-Args:" FontSize="11" Foreground="{{FgSecondary}}" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <TextBox x:Name="TxtExtraArgs" Grid.Column="1"/>
        </Grid>

        <WrapPanel Margin="0,6,0,0">
          <Button x:Name="BtnStart" Content="&gt;  Start" FontWeight="Bold"/>
          <Button x:Name="BtnUltima" Content="Ultima Refresh" Margin="6,0,0,0"/>
          <Button x:Name="BtnRepeat" Content="Repeat Last" Margin="6,0,0,0"/>
          <Button x:Name="BtnCancel" Content="Cancel" Margin="6,0,0,0" IsEnabled="False"/>
          <Button x:Name="BtnRestart" Content="Restart Show" Margin="6,0,0,0"/>
          <Button x:Name="BtnClearLog" Content="Log leeren" Margin="12,0,0,0"/>
          <Button x:Name="BtnCopyLog" Content="Log kopieren" Margin="6,0,0,0"/>
          <Button x:Name="BtnOpenLogs" Content="Logs oeffnen" Margin="6,0,0,0"/>
        </WrapPanel>

        <TextBlock x:Name="TxtStatus" Text="Bereit." FontStyle="Italic" Foreground="{{LogOk}}" Margin="0,6,0,0"/>

        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock x:Name="TxtProgressLabel" Grid.Column="0" Text="" FontSize="11" Margin="0,0,10,0" VerticalAlignment="Center"/>
          <ProgressBar x:Name="PgrProgress" Grid.Column="1" Height="12" Visibility="Collapsed"/>
          <TextBlock x:Name="TxtProgressPct" Grid.Column="2" Text="" Foreground="{{LogCmd}}" FontWeight="Bold" FontSize="11" Margin="10,0,0,0" VerticalAlignment="Center"/>
        </Grid>
      </StackPanel>
    </Border>

    <!-- Bereich 4 unten rechts: Grosser Log- & History-Bereich -->
    <Border Grid.Row="1" Grid.Column="2" Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="4" Margin="0,6,0,0">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Border Grid.Row="0" Background="{{HeaderBg}}" Padding="8,5" BorderBrush="{{Border}}" BorderThickness="0,0,0,1">
          <DockPanel LastChildFill="True">
            <TextBlock x:Name="TxtHistoryHint" DockPanel.Dock="Right" Text="" FontSize="10" Foreground="{{FgSecondary}}" VerticalAlignment="Center"/>
            <StackPanel Orientation="Horizontal">
              <Button x:Name="BtnTabLog" Content="Live-Log" FontWeight="Bold" Margin="0,0,6,0"/>
              <Button x:Name="BtnTabHistory" Content="Run-History"/>
            </StackPanel>
          </DockPanel>
        </Border>
        <Grid Grid.Row="1">
          <RichTextBox x:Name="TxtLog" IsReadOnly="True"
                       Background="{{BgLog}}" Foreground="{{FgLog}}" BorderThickness="0"
                       VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                       FontFamily="Consolas" FontSize="10.5"
                       Padding="8">
            <RichTextBox.Resources>
              <Style TargetType="{x:Type Paragraph}">
                <Setter Property="Margin" Value="0,0,0,2"/>
              </Style>
            </RichTextBox.Resources>
          </RichTextBox>
          <ListBox x:Name="LstHistory" Visibility="Collapsed" Background="{{BgLog}}" BorderThickness="0" Padding="6">
            <ListBox.ItemTemplate>
              <DataTemplate>
                <Border Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="3" Padding="8,5" Margin="0,2,0,2">
                  <DockPanel LastChildFill="True">
                    <Border DockPanel.Dock="Left" Background="{Binding StatusBg}" CornerRadius="8" Padding="8,2" MinWidth="64" Margin="0,0,10,0" VerticalAlignment="Center">
                      <TextBlock Text="{Binding StatusText}" Foreground="{Binding StatusFg}" FontWeight="Bold" FontSize="10" HorizontalAlignment="Center"/>
                    </Border>
                    <TextBlock DockPanel.Dock="Right" Text="{Binding RatioText}" Foreground="{{LogCmd}}" FontWeight="Bold" FontSize="11" Margin="10,0,0,0" VerticalAlignment="Center"/>
                    <StackPanel VerticalAlignment="Center">
                      <TextBlock Text="{Binding RunId}" FontWeight="SemiBold" FontSize="11"/>
                      <TextBlock Text="{Binding TimeText}" FontSize="10" Foreground="{{FgSecondary}}"/>
                    </StackPanel>
                  </DockPanel>
                </Border>
              </DataTemplate>
            </ListBox.ItemTemplate>
          </ListBox>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
"@

# --- Theme-Werte einsetzen ---
$script:XamlRaw = $script:XamlTemplate
foreach ($kv in $script:Theme.GetEnumerator()) {
  $script:XamlRaw = $script:XamlRaw.Replace("{{$($kv.Key)}}", $kv.Value)
}

if ($script:XamlRaw -match '\{\{[A-Za-z]+\}\}') {
  $missing = [regex]::Matches($script:XamlRaw, '\{\{([A-Za-z]+)\}\}') |
             ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
  throw "theme.ps1: Unbekannte Theme-Keys: $($missing -join ', ')"
}

# --- Window laden ---
Add-Type -AssemblyName PresentationFramework -ErrorAction Stop
Add-Type -AssemblyName PresentationCore    -ErrorAction Stop
Add-Type -AssemblyName WindowsBase         -ErrorAction Stop

$stringReader = New-Object System.IO.StringReader $script:XamlRaw
$xmlReader    = [System.Xml.XmlReader]::Create($stringReader)
try {
  $window = [Windows.Markup.XamlReader]::Load($xmlReader)
} finally {
  $xmlReader.Dispose()
  $stringReader.Dispose()
}
$script:window = $window

# --- Controls-Mapping ---
if (-not $RequiredControls) {
  $RequiredControls = @(
    "TxtBaseDir","BtnReload","BtnDoctor","BtnUpdates",
    "BtnSelectAll","BtnSelectNone","TxtSelectedCount","TxtRepoFilter","LstRepos",
    "CmbProfile","CmbAction","ChkWhatIf",
    "ChkBuild","ChkShaders","ChkWarmAll","ChkCopy","TxtExtraArgs",
    "BtnStart","BtnUltima","BtnRepeat","BtnCancel","BtnRestart",
    "BtnClearLog","BtnCopyLog","BtnOpenLogs","TxtStatus",
    "TxtWarnCount","TxtErrCount","TxtHistoryHint",
    "BtnTabLog","BtnTabHistory","TxtLog","LstHistory","PgrProgress","TxtProgressLabel","TxtProgressPct"
  )
}

$script:Controls = @{}
$missing = @()
foreach ($name in $RequiredControls) {
  $c = $script:window.FindName($name)
  if ($null -eq $c) { $missing += $name }
  else { $script:Controls[$name] = $c }
}
if ($missing.Count -gt 0) {
  throw "theme.ps1: Controls nicht im XAML gefunden: $($missing -join ', ')"
}

if ($script:Controls.ContainsKey("TxtBaseDir") -and $BaseDir) {
  $script:Controls.TxtBaseDir.Text = $BaseDir
}