# This file should be copied to: /opt/radgraph/config.ps1 and customised for your environment

## SERVER DETAILS
# Specify which OS the FreeRADIUS Server is runnning on ('Mac' | 'Linux')
$server_os = "Linux"
$local_username = "theradboss"
$server_hostname = $(hostname)

## ENTRA CONFIGURATION
# Entra UPN Suffix
$upn_suffix = "@cleary.au"
# Entra Cache Filename (must end in .json)
$entra_cache_filename = "/opt/radgraph/entra_cache.json"
$intune_cache_filename = "/opt/radgraph/intune_cache.json"
# Entra Tenant ID
$TenantId = "YOUR-ENTRA-TENANT-ID-HERE"
# Entra App/Client ID
$ClientId = "YOUR-ENTRA-APPCLIENT-ID-HERE"
# App Entra Certificate.
$entra_certificate = "/opt/radgraph/radgraph.pfx"


## CRL CONFIGURATION

# ADDS CRL FullPath
$root_ca_filename = "ca.cer"
$root_ca_source_path = "/home/$local_username/$root_ca_filename"
$crl_filename = "ca.crl"
$crl_source_path = "/home/$local_username/$crl_filename"
# FreeRADIUS CRL Fullpath
$freeradius_crl_fullpath = "/etc/freeradius/3.0/certs/ca_and_crl.pem"


## USER DETAILS CONFIGURATION

# The format of User-Name returned in the RADIUS attribute is, by default as follows: Display Name (CommonName)
# This is because in my environment I don't have "human readable" usernames
# which makes looking at logging and the Fortigate interface less useful.

# You can change the $return_raw_username value below to $true to make it return the raw value provided for lookup
$return_raw_username = $false

# Add an entry as below for each Entra RADIUS Group that will be used to assign users to a VLAN.
# The vlan number will be used to drop the user into the correct VLAN via the Radius response
# Lower priority is preferred over higher in the event a user is in two VLAN groups. 
# and the web_filter_class can be used to identify users e.g. via RSSO to a Fortigate.

# $entra_cache["GROUP_NAME"] = @{
# 	vlan = "VLAN_ID"
#   web_filter_class = "CLASS_NAME"
# }

# Initialise the Array
$radius_entra_groups = @{}

# VLAN Groups
$radius_entra_groups["Parents"] = @{
	priority = "1"
	vlan = "100"
    web_filter_class = "parents"
}
$radius_entra_groups["Kids"] = @{
	priority = "1"
	vlan = "200"
    web_filter_class = "kids"
}

# RSSO Attribute Only Groups
$radius_entra_groups["John"] = @{
	priority = "1000"
    web_filter_class = "john"
}

# Default values for users where no entry is matched from Entra/Intune
$default_vlan = "100"
$default_web_filter_class = "guest"




## LOGGING / MONITORING CONFIGURATION
# Pushover Credentials
$enable_pushover = $false # or $true
$pushover_user = "PUT A USER HERE"
$pushover_token = "PUT A TOKEN HERE"
# Influx Details
$log_influx = $false # or $true
$influx_server = "INFLUX_SERVER:PORT"
$influx_token = "PUT A TOKEN HERE"
$influx_org = "ORG NAME"
$influx_db = "DATABASE"