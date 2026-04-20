# Functions
function Get-TimeStamp {
	# Returns date and time in format: [2020-02-18 12:12:57]
    return (Get-Date).ToString("yyyy-MM-dd HH\hmm\mss\s")
}

function Get-FSdate {
	# Returns date in format: 2020-02-18
  return "{0:yyyy-MM-dd}" -f (Get-Date)  
}


# Converts provided MAC Address to lowercase and : separated
function Convert-NormaliseMACAddress {
    param (
        [Parameter(Mandatory = $true)]
        [string]$address,
        [switch]$OutHyphens,
        [switch]$OutSpaces
    )

    # Remove spaces, dashes, and colons
    $cleaned = $address.tolower() -replace '[-:\s]', ''

    # Choose separator
    if ($OutSpaces) {
        $sep = ' '
    } elseif ($OutHyphens) {
        $sep = '-'
    } else {
        $sep = ':'
    }

    # Insert separator every 2 characters
    ($cleaned -split '(.{2})' | Where-Object { $_ }) -join $sep
}

function Write-LogMessage($message) {
	# To log file
	Write-Output "$(Get-TimeStamp) $message" | Out-file $path_to_log -append
	# To stdout
	if ($debugging) {
		Write-Host "$(Get-TimeStamp) Log: $message" -ForegroundColor Yellow
	}
}

function Show-InteractiveMenu {
    Write-Host ""
    Write-Host "Select an option (or type 'exit' to quit):"
    Write-Host "1. Lookup CommonName"
    Write-Host "2. Lookup User in Entra Cache"
    Write-Host "3. Lookup Device in Intune Cache"
    Write-Host ""
    Write-Host "5. Show Entra cache"
    Write-Host "6. Show Intune cache"
    Write-Host ""
    Write-Host "10a. Update Full Entra cache"
    Write-Host "10b. Update Entra cache (for one upn)"
    Write-Host "11. Reset/Clear Entra cache"
    Write-Host ""
	Write-Host "20. Update Intune cache"
    Write-Host "21. Reset/Clear Intune cache"
    Write-Host ""
    Write-Host "30. Show configured Entra RADIUS groups"
}

function Connect-GraphAppCert1Password {
	# Used to testing on a local Mac etc.
    param (
        [string]$vault_api_creds_name,
		[bool]$debugging = $script:debugging ?? $false
    )

    if (-not $vault_api_creds_name) {
        throw "❌ vault_api_creds_name is required. Specify the name of the 1Password item to retrieve credentials from."
    }

    Write-TnLogMessage "🔐 Connecting to Microsoft Graph using certificate credentials from 1Password item '$vault_api_creds_name'..."

    try {
        $secretItemJson = op item get $vault_api_creds_name --format json 2>$null
        if (-not $secretItemJson) {
            throw "❌ 1Password item '$vault_api_creds_name' not found or accessible."
        }

        $secretItem = $secretItemJson | ConvertFrom-Json
        $client_id   = $secretItem.fields | Where-Object { $_.label -eq "client_id" }   | Select-Object -ExpandProperty value
        $tenant_id   = $secretItem.fields | Where-Object { $_.label -eq "tenant_id" }   | Select-Object -ExpandProperty value
        $cert_base64 = $secretItem.fields | Where-Object { $_.label -eq "cert_base64" } | Select-Object -ExpandProperty value
        $cert_pass   = $secretItem.fields | Where-Object { $_.label -eq "cert_pass" }   | Select-Object -ExpandProperty value

        if (-not $client_id -or -not $tenant_id -or -not $cert_base64 -or [string]::IsNullOrWhiteSpace($cert_pass)) {
            throw "❌ Missing required field(s) in 1Password item '$vault_api_creds_name'. Required: client_id, tenant_id, cert_base64, cert_pass"
        }

        if ($debugging) {
            Write-TnLogMessage "🔎 client_id: $client_id"
            Write-TnLogMessage "🔎 tenant_id: $tenant_id"
        }

        # Convert PFX from base64
        $certBytes = [Convert]::FromBase64String($cert_base64)

        # Set key storage flags
        $certFlags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::Exportable -bor `
                     [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::PersistKeySet

        # Load X509 certificate from byte array
        $certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2(
            $certBytes,
            (ConvertTo-SecureString $cert_pass -AsPlainText -Force),
            $certFlags
        )

		if ($debugging) {
			write-host $certificate
		}

        # Connect using certificate
        Connect-MgGraph -ClientId $client_id -TenantId $tenant_id -Certificate $certificate -ErrorAction Stop -NoWelcome
        Write-TnLogMessage "✅ Connected to Microsoft Graph as app: $client_id (certificate)"
    }
    catch {
        Write-TnLogMessage "❌ Connect-MgGraph failed: $($_.Exception.Message)"
        # $Error[0] | Format-List * -Force
        throw
    }
}


function Connect-GraphAppCertLocal {
	
	# Import Certificate to Auth to Entra App
	[X509Certificate]$certificate = Get-PfxCertificate -FilePath "$entra_certificate" -NoPromptForPassword
	
	if ($debugging) {
		Write-LogMessage $path_to_certificate
	}
	
	# Connect to MS Graph
	if ($debugging) {
		Write-LogMessage "Connecting MgGraph now."
	}
	
	Connect-MgGraph -ClientId $ClientId -TenantId $TenantId -Certificate $certificate -NoWelcome
	
}


function Send-PushoverNotification {
	
    param(
        [Parameter(Mandatory)][string]$token,
        [Parameter(Mandatory)][string]$user,
        [Parameter(Mandatory)][string]$message,
		[switch]$debugging
    )

	## result=$(curl -s \
	## 	--form-string "token=$token" \
	## 	--form-string "user=$user" \
	## 	--form-string "message=$message." \
	## 	https://api.pushover.net/1/messages.json)

    try {
        return Invoke-RestMethod -Uri "https://api.pushover.net/1/messages.json" -Method Post -Form @{
            token   = $token
            user    = $user
            message = $message
        } -ErrorAction Stop
    } catch {
        if ($_.Exception -and $_.ErrorDetails -and $_.ErrorDetails.Message) {
            return $_.ErrorDetails.Message
        } else {
            return @{ error = $_.Exception.Message }
        }
    }
	
}


# Intialise Cache from Disk
function Import-EntraCache {
    if (Test-Path $entra_cache_filename) {
        $global:entra_cache = Get-Content -Raw -Path $entra_cache_filename | ConvertFrom-Json -AsHashtable
    } else {
        $global:entra_cache = @{}
    }
}


## FUNCTION FOR LOOKING UP CACHE ENTRIES
function Get-EntraCacheItem {
    param(
        [string]$common_name
    )
	
	if (-not $intune_cache.ContainsKey($common_name)) {
		Write-LogMessage "❌ CommonName $common_name not found in Intune Cache. Will check if $common_name is a valid username now."
		$upn = $common_name		
    } else {
		Write-LogMessage "✅ $common_name is a valid serial with user. Getting user group(s) now."
		$upn = $intune_cache[$common_name].username
    }
	
	if (-not $entra_cache.ContainsKey($upn)) {
		Write-LogMessage "❌ User $common_name not found in Cache(s)."
		#throw
    } else {
		Write-LogMessage "✅ User $common_name is a valid user. Getting group(s) now."
		return [PSCustomObject]@{
			upn   = $upn
			upn_data  = $entra_cache[$upn]
		}
    }
}

## FUNCTIONS FOR CACHING USERS -> JSON
function Save-EntraCache {
    $entra_cache | ConvertTo-Json -Depth 5 | Set-Content -Path $entra_cache_filename -Force
}

function Reset-EntraCache {
    $confirmation = Read-Host "⚠️  This will reset the entire Entra cache. Type 'RESET' to confirm"

    if ($confirmation -ne "RESET") {
        Write-LogMessage "❌ Reset cancelled by user."
        return
    }

    $global:entra_cache = @{}
    Save-EntraCache
    Write-LogMessage "✅ Entra Cache Reset"
}

function Set-EntraCacheItem {
    param(
        [string]$username,
        [string]$display_name = $null,
        [int]$vlan = $null,
        [string]$web_filter_class = $null
    )

    if (-not $entra_cache.ContainsKey($username)) {
        $entra_cache[$username] = @{}
    }

    $entra_cache[$username].display_name     = $display_name
    $entra_cache[$username].vlan             = $vlan
    $entra_cache[$username].web_filter_class = $web_filter_class

    Save-EntraCache
}

# Used for caching usernames which may have a certificate!
function Update-EntraCacheFromCloud {
	param(
		[string]$user_to_refresh
	)

	if ($user_to_refresh) {
		# Get one users from Directory
		$users = Get-MgUser -UserId "$user_to_refresh"			
	} else {
		# Get all users from Directory
		$users = Get-MgUser -All			
	}

	if ($debugging){
		$users | format-table
	}
	
	foreach ($user in $users) {
		
	    if ($user.UserPrincipalName -notlike "*$upn_suffix") {
	        continue
	    }
		
		# Get Groups for user
		$user_groups = (Get-MgUserMemberOf -UserId $user.Id) | Select-Object Id,@{n='DisplayName';e={ $_.AdditionalProperties['displayName'] }}
		
		if ($debugging){
			Write-LogMessage "Groups for user: $($user.UserPrincipalName)"
			$user_groups | format-table
		}
		
		# Filter Groups to only keep groups that match keys in $radius_entra_groups (as defined in the config.ps1 file e.g. "Internet Filter - Junior Student" etc.
		$matching_groups = $user_groups | Where-Object {
		    $_.DisplayName -and $radius_entra_groups.ContainsKey($_.DisplayName)
		}
		
		if ($debugging) {
		    Write-LogMessage "Matching Entra RADIUS Groups for $($user.UserPrincipalName):"
		    $matching_groups | Format-Table
		}

		# Get all matching entries from $radius_entra_groups
		$matched_entries = $matching_groups |
		    Where-Object { $radius_entra_groups.ContainsKey($_.DisplayName) } |
		    ForEach-Object {
		        [PSCustomObject]@{
		            GroupName = $_.DisplayName
		            Priority  = [int]$radius_entra_groups[$_.DisplayName].priority
		            Vlan      = $radius_entra_groups[$_.DisplayName].vlan
		            WebFilter = $radius_entra_groups[$_.DisplayName].web_filter_class
		        }
		    }

		if ($matched_entries.Count -eq 0) {
			Write-LogMessage "⚠️ $($user.UserPrincipalName) has no RADIUS Group matches."
		    # No group matched
		    Set-EntraCacheItem -username $user.UserPrincipalName.Replace($upn_suffix, '') `
		                       -display_name $user.DisplayName `
		                       -vlan $default_vlan `
		                       -web_filter_class $default_web_filter_class
		} else {
			Write-LogMessage "✅ $($user.UserPrincipalName) has RADIUS Group matche(s). Choosing highest priority."
		    $top_match = $matched_entries | Sort-Object Priority | Select-Object -First 1

		    Set-EntraCacheItem -username $user.UserPrincipalName.Replace($upn_suffix, '') `
		                       -display_name $user.DisplayName `
		                       -vlan $top_match.Vlan `
		                       -web_filter_class $matched_entries.WebFilter
		}
		
	}

}


## FUNCTIONS FOR DEBUGGING CACHE

function Show-EntraCache {

    if (-not $global:entra_cache) {
        Write-LogMessage "entra_cache is not initialized."
        return
	} else {
		Write-LogMessage "entra_cache is initialized."
	}

    $entra_cache.GetEnumerator() | Sort-Object username | ForEach-Object {
        [PSCustomObject]@{
            username         = $_.Key
            display_name         = $_.Value.display_name
            vlan             = $_.Value.vlan
            web_filter_class   = $_.Value.web_filter_class
        }
    } | Format-Table -AutoSize
}

function Show-IntuneCache {

    if (-not $global:intune_cache) {
        Write-LogMessage "intune_cache is not initialized."
        return
	} else {
		Write-LogMessage "intune_cache is initialized."
	}

    $intune_cache.GetEnumerator() | Sort-Object hostname | ForEach-Object {
        [PSCustomObject]@{
            hostname         = $_.Key
            username         = $_.Value.username
        }
    } | Format-Table -AutoSize
}




## INTUNE CACHE (Device Hostnames -> Usernames)

# Intialise Cache from Disk
function Import-IntuneCache {
    if (Test-Path $intune_cache_filename) {
        $global:intune_cache = Get-Content -Raw -Path $intune_cache_filename | ConvertFrom-Json -AsHashtable
    } else {
        $global:intune_cache = @{}
    }
}

## FUNCTIONS FOR CACHING DEVICES -> JSON
function Save-IntuneCache {
    $intune_cache | ConvertTo-Json -Depth 5 | Set-Content -Path $intune_cache_filename -Force
}

function Reset-IntuneCache {
    $confirmation = Read-Host "⚠️  This will reset the entire Intune cache. Type 'RESET' to confirm"

    if ($confirmation -ne "RESET") {
        Write-LogMessage "❌ Reset cancelled by user."
        return
    }

    $global:intune_cache = @{}
    Save-IntuneCache
    Write-LogMessage "✅ Entra Cache Reset"
}

function Set-IntuneCacheItem {
    param(
        [string]$hostname,
        [string]$username = $null
    )

    if (-not $intune_cache.ContainsKey($hostname)) {
        $intune_cache[$hostname] = @{}
    }

    $intune_cache[$hostname].hostname = $hostname
    $intune_cache[$hostname].username = $username

    Save-IntuneCache
}

# Used for caching hostnames of registered devices which may have a certificate
function Update-IntuneCacheFromCloud {

	# Get all users from Directory
	$devices = Get-MgDeviceManagementManagedDevice -All | Select-Object SerialNumber, @{Name='username';Expression={$_.UserPrincipalName -split '@' | Select-Object -First 1}}

	if ($debugging){
		$devices | format-table
	}
	
	foreach ($device in $devices) {
		
		if ($device.username) {
			Write-LogMessage "✅ $($device.SerialNumber) device belongs to $($device.username) found. Adding to array."    	
		    Set-IntuneCacheItem -hostname $device.SerialNumber -username $device.username
		} else {
			Write-LogMessage "⚠️ device $($device.SerialNumber) has no user attached."
		}
		
	}

}

## FUNCTION FOR LOOKING UP CACHE ENTRIES
function Get-IntuneCacheItem {
    param(
        [string]$common_name
    )

	if (-not $intune_cache.ContainsKey($common_name)) {
		Write-LogMessage "❌ Common Name $common_name not found in Intune Cache."
		#throw
    } else {
		return $intune_cache[$common_name]			
    }
}





function Write-Influx3 {
    param(
        [string]$Server,
        [string]$Org,
        [string]$Bucket,
        [string]$Token,
        [string]$Measure,
        [hashtable]$Metrics,
        [hashtable]$Tags
    )

	$url = "http://$Server/api/v2/write?org=$Org&bucket=$Bucket&precision=s"

	$headers = @{ "Authorization" = "Token $Token"}
	
    $tag_str = ($Tags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ","

    #$metric_str = ($Metrics.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ","
    
	$metric_str = ($Metrics.GetEnumerator() | ForEach-Object { "$($_.Key)=`"$($_.Value)`"" }) -join ","
	
	$body = "$Measure,$tag_str $metric_str"

	if ($debugging){
		Write-LogMessage "Influx url: $url"
		Write-LogMessage "Influx body: $body"
	}

    try {
	    Invoke-RestMethod -Uri "$url" `
	        -Headers $headers `
	        -Method Post -Body "$body"
	} catch {
	    Write-LogMessage "❌ Influx write failed: $_"
		return $_
	}
}



function Send-DefaultVlanAndClass {
	
	$body = @()
	$body += 'Tunnel-Private-Group-Id := "' + $default_vlan + '"'
	$body += 'Class := "' + $default_web_filter_class + '"'

	return $body -join "`n"
	
}



## FUNCTION USED BY lookup_daemon LOOKING UP CACHE ENTRIES

function Get-LookupCommonName {
	param (
		[string]$CommonName,
		[string]$WapName,
		[string]$stationMACAddr,
		[string]$TLSSerial,
		[string]$wap_mac,
		[string]$connect_info
		)
		
	if (-not $CommonName) {
		
		# Log Result
		Write-LogMessage "⚠️ No CommonName provided. Returning defaults."
		# Return Defaults
		Send-DefaultVlanAndClass
	
	} else {
	
		$user_details = Get-EntraCacheItem -common_name $CommonName
	
		if ($debugging) {
			Write-LogMessage "Display Name is: $($user_details.upn_data.upn_data.display_name)"
			Write-LogMessage "VLAN is: $($user_details.upn_data.vlan)"
			Write-LogMessage "Web Filter is: $($user_details.upn_data.web_filter_class)"
		}
	
		if ($user_details.upn -ne $null) {
			
		    $body = @()
			if ($return_raw_username -eq $true) {
		    	$body += "User-Name := ""$($user_details.upn)"""
			} else {
				$body += "User-Name := ""$($user_details.upn_data.display_name) ($($user_details.upn))"""
			}

		    $body += "Tunnel-Private-Group-Id := ""$($user_details.upn_data.vlan)"""
		
		    $web_filter = $user_details.upn_data.web_filter_class
		    if ([string]::IsNullOrWhiteSpace($web_filter)) {
				$body += 'Class := "' + $default_web_filter_class + '"'
		    } else {
				$body += ($web_filter -split '\s+' | ForEach-Object { 'Class := "' + $_ + '"' })
		    }
		
		    $body -join "`n"
			
			# Log Result
			$message = "✅ $($user_details.upn_data.display_name) (CN=$CommonName) authenticated successfully and was added to VLAN $($user_details.upn_data.vlan) with web-filter-class: $($user_details.upn_data.web_filter_class)."
		
		} else {

			# Log Result
			Write-LogMessage "⚠️ No user found to match CommonName provided. Returning defaults."
			
			# Return Defaults
			Send-DefaultVlanAndClass

			# Log Result
			$message = "✅ CN=$CommonName authenticated successfully and was added to default VLAN: $default_vlan with default web-filter-class: $default_web_filter_class."

		}	
		
		Write-LogMessage $message
		
		if ($debugging){ 
			if ($enable_pushover) { 
				Write-LogMessage "✍️ Sending Pushover Notification -- user: $($pushover_user)."
				$pushover_result = Send-PushoverNotification -user "$pushover_user" -token "$pushover_token" -message $message
				if($pushover_result){ Write-LogMessage $pushover_result	}
			}
		}
		
		if ($debugging){ 
			Write-LogMessage "✍️ Writing summary to Influx -- user: $($user_details.upn); vlan: $($user_details.upn_data.vlan)."
		}
		
		$measure = "auth_event"
		$tags = @{ type = "eaptls"; rad_server = $server_hostname }
		
		if ($connect_info -match 'CONNECT\s+(?<tx>\d+)\/(?<rx>\d+)Mbps\(Tx\/Rx\)\s+(?<protocol>11\w+?)_(?<band>\d+G)') {
		    $tx        = "$($matches.tx)Mbps"
		    $rx        = "$($matches.rx)Mbps"
		    $protocol  = $matches.protocol
		    $band      = "$($matches.band)Hz"
		}
				
		$classes = $web_filter -split '\s+'
		
		if ( $user_details.upn -ne $null){
			$metrics = @{ user = $user_details.upn;	display_name = $user_details.upn_data.display_name;	vlan = $user_details.upn_data.vlan; wap = $WapName; station = $stationMACAddr; cn = $CommonName; tls_serial = $TLSSerial; web_filter_class =  $($classes -join '; '); protocol = $protocol; band = $band; tx = $tx; rx = $rx }
		} else {
			$metrics = @{ user = $CommonName;	display_name = $CommonName;	vlan = $default_vlan; wap = $WapName; station = $stationMACAddr; cn = $CommonName; tls_serial = $TLSSerial; web_filter_class =  $default_web_filter_class; protocol = $protocol; band = $band; tx = $tx; rx = $rx }
		}
		
		if($log_influx) {
			$result = Write-Influx3 -Server "$influx_server" -Org $influx_org -Token $influx_token -Bucket $influx_db -Measure $measure -Tags $tags -Metrics $metrics			
		}
		
		if($debugging){ Write-LogMessage "$result" }
	
	}
	
}