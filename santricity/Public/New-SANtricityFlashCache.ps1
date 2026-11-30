<#
.SYNOPSIS
Creates an SSD cache using the SANtricity 12.1x API.

.DESCRIPTION
Creates an SSD cache named SSD_Cache from explicitly selected SSD drive IDs.
Existing volumes are not automatically enabled for caching. The controller validates
drive eligibility and security prerequisites.

.PARAMETER DiskDriveId
One or more SSD drive IDs. Use Get-SANtricityDrive to inspect available drives.

.PARAMETER Encrypted
Creates a security-enabled cache. All selected drives must be security capable and
security key management must be configured. Security cannot be changed after creation.
Defaults to false.

.EXAMPLE
New-SANtricityFlashCache -DiskDriveId 'driveRef1','driveRef2' -Encrypted:$false -WhatIf
#>
function New-SANtricityFlashCache {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [ValidateScript({ -not [string]::IsNullOrWhiteSpace($_) })]
        [string[]]$DiskDriveId,

        [Parameter()]
        [switch]$Encrypted
    )

    $body = @{
        name = 'SSD_Cache'
        driveIds = $DiskDriveId
        enableExistingVolumes = $false
        enableSecurity = $Encrypted.IsPresent
    }

    if ($PSCmdlet.ShouldProcess(($DiskDriveId -join ', '), 'Create SSD_Cache')) {
        return Invoke-SANtricityRequest -Method POST -Path '/ssd-caches' -Body $body -ErrorAction Stop
    }
}
