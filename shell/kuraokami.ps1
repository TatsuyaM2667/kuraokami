# kuraokami PowerShell integration (Windows PowerShell 5.1 and PowerShell 7). Runs after $PROFILE, so the
# prompt it wraps is yours. Marks prompts and commands (OSC 133), the directory (OSC 7) and the title.
if ($env:KURAOKAMI_SHELL_DIR -and -not $global:__ko) {
	$global:__ko = @{ Prompt = $function:prompt; Read = $function:PSConsoleHostReadLine; Running = $false }

	function global:prompt {
		$ok = $?; $code = $global:LASTEXITCODE # before anything else changes them
		$e = [char]27; $b = "$e\"; $marks = ''
		if ($global:__ko.Running) {
			$global:__ko.Running = $false
			$marks += "$e]133;D;$(if ($ok) { 0 } elseif ($code) { $code } else { 1 })$b"
		}
		$loc = $ExecutionContext.SessionState.Path.CurrentLocation
		if ($loc.Provider.Name -eq 'FileSystem') {
			$dir = $loc.ProviderPath -replace '\\', '/'
			$url = ($dir.Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
			$marks += "$e]7;file://$([Environment]::MachineName)/$($url.TrimStart('/'))$b"
			$short = $loc.ProviderPath
			if ($HOME -and $short.StartsWith($HOME)) { $short = '~' + $short.Substring($HOME.Length) }
			$marks += "$e]2;$short$b"
		}
		$global:LASTEXITCODE = $code
		"$marks$e]133;A$b$(& $global:__ko.Prompt)"
	}

	if ($global:__ko.Read) {
		function global:PSConsoleHostReadLine {
			$line = & $global:__ko.Read
			if ("$line".Trim()) {
				$global:__ko.Running = $true
				$e = [char]27; $title = $line -replace '[\x00-\x1f\x7f-\x9f]', ''
				[Console]::Write("$e]133;C$e\$e]2;$title$e\")
			}
			$line
		}
	}
}
