param (
	[Switch]$update_cache_now,
	[Switch]$listener_daemon,
	[Switch]$refresh_crl_from_file,
	[Switch]$interactive,
	[Switch]$debugging
)

## Get Config & Functions

# Import Config
$path_to_config = "/opt/radgraph/config.ps1"
if ($debugging){
	Write-Host "Config Path: $path_to_config"
}

try {
	. ("$path_to_config")
	} catch {
	Write-Host "⚠️ Error reading settings file from: $path_to_config" -ForegroundColor Yellow
	exit
}

# Import Functions
$path_to_functions = Join-Path -Path $PSScriptRoot -ChildPath "functions.ps1"
if ($debugging){
	Write-Host "Functions Path: $path_to_functions"
}

try {
	. ("$path_to_functions")
	} catch {
	Write-Host "⚠️ Error reading functions file from: $path_to_functions" -ForegroundColor Yellow
	exit
}

# Prepare the Log Path based on platform
if ($server_os -eq "Linux") {
    $path_to_log = "/var/log/radgraph/radgraph_$(Get-FSdate).log"
} elseif ($server_os -eq "Mac") {
    $path_to_log = "/Users/$local_username/radgraph_$(Get-FSdate).log"
}

# Check if log exists and if not, create with right permissions
if (-not $(Test-Path $path_to_log)) {
	/usr/bin/touch $path_to_log
	/usr/bin/chmod 666 $path_to_log
}

if ($debugging_mode) {
	Write-LogMessage "Config Path: $path_to_config"
	Write-LogMessage "Functions Path: $path_to_functions"
	Write-LogMessage "Log Path: $path_to_log"
}


## SCRIPT RUNTIME LOGIC STARTS HERE

Import-IntuneCache
Import-EntraCache


if ( $update_cache_now ) {
	# needs to be run with sudo in crontab
	
	Import-Module Microsoft.Graph.Users

	Connect-GraphAppCertLocal

	Update-EntraCacheFromCloud

	Update-IntuneCacheFromCloud

	if ($server_os -eq "Linux") {
		Write-Output "Restarting radgraph lookup daemon now."
		systemctl restart radgraph-lookup.service
	}
	
	exit # halt script here (e.g. don't show menu loop)

}

if ($listener_daemon) {
	
	# Prepare the Log Path based on platform
	if ($server_os -eq "Linux") {
	    $path_to_log = "/var/log/radgraph/lookup_$(Get-FSdate).log"
	} elseif ($server_os -eq "Mac") {
	    $path_to_log = "/Users/$local_username/lookup_$(Get-FSdate).log"
	}
	
	$port  = 5050

	$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port)
	$listener.Start()

	while ($true) {
	    $client = $listener.AcceptTcpClient()
	    $stream = $client.GetStream()
	    $reader = [IO.StreamReader]::new($stream)
	    $writer = [IO.StreamWriter]::new($stream); $writer.AutoFlush = $true

	    $req = $reader.ReadLine()

	    # Expect: "CommonName WapName"
	    $common_name, $wap_name, $station_mac, $tls_serialnumber, $wap_mac, $connect_info = $req -split ' ', 6

	    $resp = Get-LookupCommonName -CommonName $common_name -WapName $wap_name -stationMACAddr $(Convert-NormaliseMACAddress -address $station_mac) -TLSSerial $tls_serialnumber -wap_mac $(Convert-NormaliseMACAddress -address $wap_mac) -connect_info $connect_info

	    # Write multiline FreeRADIUS output
	    $writer.WriteLine($resp)

	    $client.Close()
	}
	
}

if ( $refresh_crl_from_file ) {

	# Powershell script to refresh CRL for devices
	# The CA's CRL needs to have been copied to $crl_source_path
	# Needs to be run with sudo (e.g. in crontab)

	$date = (Get-Date).ToString("yyyy-MM-dd_HH'h'mm'm'")

	$last_write = (Get-Item $crl_source_path).LastWriteTime
	$age_hours  = (New-TimeSpan -Start $last_write -End (Get-Date)).TotalHours

	if ($age_hours -gt 12) {
		$message = "⚠️ CRL is out of date on $(hostname) and cannot be updated. Last CRL write: $last_write. CRL Age Hours: $age_hours"
		Send-PushoverNotification -user $pushover_user -token $pushover_token -message $message
	    Write-LogMessage $message
	    exit 1
	}

	# Continue and update CRL then restart FreeRADIUS
	openssl crl -in "$crl_source_path" -inform DER -out "/home/$local_username/crl_$date.pem"
	cat "$root_ca_source_path" "/home/$local_username/crl_$date.pem" > "/home/$local_username/ca_and_crl_$date.pem"
	cp "/home/$local_username/ca_and_crl_$date.pem" "$freeradius_crl_fullpath"

	chown freerad:freerad "$freeradius_crl_fullpath"
	chmod 550 "$freeradius_crl_fullpath"

	if ($server_os -eq "Linux") {
		Write-LogMessage "Restarting FreeRADIUS Server now."
		systemctl restart freeradius.service
	}

	## TEST COMMANDS
	$errors = [System.Collections.Generic.List[string]]::new()

	function Add-Err($msg) { $script:errors.Add($msg) | Out-Null }

	# Paths used below
	$crl_pem      = "/home/$local_username/crl_$date.pem"
	$combined_pem = "/home/$local_username/ca_and_crl_$date.pem"
	$final_pem    = "/etc/freeradius/3.0/certs/ca_and_crl.pem"

	# 1) openssl output exists + non-empty
	try {
	    if (-not (Test-Path $crl_pem)) { Add-Err "Missing CRL PEM is: $crl_pem" }
	    elseif ((Get-Item $crl_pem).Length -eq 0) { Add-Err "Empty CRL PEM is: $crl_pem" }
	} catch { Add-Err "CRL PEM check failed is: $($_.Exception.Message)" }

	# 2) combined exists + contains valid CRL
	try {
	    if (-not (Test-Path $combined_pem)) { Add-Err "Missing combined PEM is: $combined_pem" }
	    else {
	        & openssl crl -in $combined_pem -noout > $null
	        if ($LASTEXITCODE -ne 0) { Add-Err "Combined PEM does not contain a valid CRL is: $combined_pem" }
	    }
	} catch { Add-Err "Combined PEM check failed is: $($_.Exception.Message)" }

	# 3) final file exists
	try {
	    if (-not (Test-Path $final_pem)) { Add-Err "Missing final PEM is: $final_pem" }
	} catch { Add-Err "Final PEM existence check failed is: $($_.Exception.Message)" }

	# 4) ownership freerad:freerad (reliable on Linux)
	try {
	    if (Test-Path $final_pem) {
	        $owner = (& stat -c "%U" $final_pem).Trim()
	        $group = (& stat -c "%G" $final_pem).Trim()
	        if ($owner -ne 'freerad' -or $group -ne 'freerad') {
	            Add-Err "Wrong owner/group is: $owner`:$group for $final_pem"
	        }
	    }
	} catch { Add-Err "Ownership check failed is: $($_.Exception.Message)" }

	# 5) perms 550
	try {
	    if (Test-Path $final_pem) {
	        $mode = (& stat -c "%a" $final_pem).Trim()
	        if ($mode -ne '550') { Add-Err "Wrong permissions is: $mode (expected 550) for $final_pem" }
	    }
	} catch { Add-Err "Permissions check failed is: $($_.Exception.Message)" }

	# 6) freeradius active
	try {
	    & systemctl is-active --quiet freeradius
	    if ($LASTEXITCODE -ne 0) { Add-Err "FreeRADIUS is not active after restart" }
	} catch { Add-Err "systemctl check failed is: $($_.Exception.Message)" }

	# ---- summary (no early exit) ----
	if ($errors.Count -eq 0) {
		$message = "✅ CRL has been updated on $(hostname) to $final_pem. Last CRL write: $last_write. CRL Age Hours: $age_hours"
		if ($enable_pushover) { Send-PushoverNotification -user $pushover_user -token $pushover_token -message $message }
		Write-LogMessage $message
	    exit 0
	} else {
	    $message = "⚠️ CRL update failed on $(hostname) and cannot be updated. $($errors | ForEach-Object { Write-Host " - $_" })."
		if ($enable_pushover) { Send-PushoverNotification -user $pushover_user -token $pushover_token -message $message }
		Write-LogMessage $message
	    exit 1
	}
	
}

if ($interactive) {

	Import-Module Microsoft.Graph.Users
	
	Connect-GraphAppCertLocal
	
	# Menu Loop
	do {
	    if ($debugging) {
	        Write-LogMessage "Displaying interactive menu..."
	    }
	
	    Show-InteractiveMenu
		
	    $choice = Read-Host "Enter choice"
	
	    switch ($choice) {
	        "1" { $CommonName = Read-Host "Enter CommonName to lookup"; Get-EntraCacheItem -common_name "$CommonName"  | out-host}
	        "2" { $username = Read-Host "Enter Username to lookup"; Get-EntraCacheItem -common_name "$username"  | out-host}
	        "3" { $serial = Read-Host "Enter Device Serial to lookup"; Get-IntuneCacheItem -common_name "$serial"  | out-host}
	
	        "5" { Show-EntraCache }
			"5.summary" { $global:entra_cache.Values | Group-Object web_filter_class | Select-Object Name, Count | out-host }
			"5.group" { $search_group = Read-Host "Enter group to output"; $global:entra_cache.Values | Where-Object { $_.web_filter_class -eq $search_group } | Select-Object display_name, vlan, web_filter_class | Format-Table display_name, vlan, web_filter_class -AutoSize | Out-Host }
		
	        "6" { Show-IntuneCache }
		
	        "10a" { Update-EntraCacheFromCloud }
	        "10b" { $user_to_refresh = Read-Host "Enter UPN (incl. domain) to refresh"; Update-EntraCacheFromCloud -user_to_refresh $user_to_refresh }
	
			"11" { Reset-EntraCache }
	
	        "20" { Update-IntuneCacheFromCloud }
			"21" { Reset-IntuneCache }
	
			"30" { $radius_entra_groups | Format-Table }
	
	        "exit" { Write-LogMessage "Exiting."; Disconnect-MgGraph; exit }
	        ".getallusers" { Get-MgUser -All | out-host }
	        ".countallusers" { (Get-MgUser -All).count | out-host }
	        ".context" { Get-MgContext | out-host }
	        ".exit" { Write-LogMessage "Exiting."; exit }
	        ".scopes" { (Get-MgContext).Scopes | out-host }
	        ".custom" { $custom_command = Read-Host "Enter command to run against Entra"; Invoke-Expression $custom_command | out-host }
	        default { Write-Host "❌ Invalid option. Try again." }
	    }
	} while ($true)

}
