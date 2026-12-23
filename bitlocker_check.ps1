# Variables 
$Drive = "C:"
$ErrorActionPreference = "Stop"
$Domain = "bayvillage.local"

# Retrieve the computer's hostname and check if domain joined
$Computer = (Get-CimInstance Win32_ComputerSystem)
$ComputerName = $Computer.Name

if ( -not $Computer.PartOfDomain -or $Computer.Domain -ne $Domain) {
    throw "Computer is not a domain joined."
}

# Verify that the computer has a TPM. and is ready
$TPM = Get-Tpm

if (-not $TPM.TpmPresent -or -not $TPM.TpmReady) {
    Throw "Tpm not ready or present"
}

# Check whether the computer can communicate with a domain controller.
$DC = nltest /dsgetdc:$Domain

if ($LASTEXITCODE -ne 0) {
    throw "Unable to locate a domain controller for $Domain"
}
Write-Output "Successfully located domain controller."

# Check if BitLocker status is fullyencrypted not fullyencrypted or other
$BitLockerStatus = Get-BitLockerVolume -MountPoint $Drive

if ($BitLockerStatus.VolumeStatus -eq "FullyEncrypted") {
    Write-Output "Drive is fully encrypted with Bitlocker"
} elseif ($BitLockerStatus.VolumeStatus -eq "FullyDecrypted") {
    Write-Output "Drive needs encryption."
} else {
    Write-Output "Current BitLocker status: $($BitLockerStatus.VolumeStatus)"
}

#Check if BitLocker enabled
# Check whether BitLocker protection is enabled
if ($BitLockerStatus.ProtectionStatus -eq "On") {
    Write-Output "BitLocker protection is enabled."
} else {
    Write-Output "BitLocker protection is currently disabled."
}

# Retrieve existing recovery password protectors, if none, create one
$RecoveryProtector = $BitLockerStatus.KeyProtector |
    Where-Object { $_.KeyProtectorType -eq "RecoveryPassword" }

    if (-not $RecoveryProtector) {     #If no KeyProtector exists, it creates one in the below lines
        Write-Output "No recovery password protector found."
        Add-BitLockerKeyProtector `
            -MountPoint $Drive `
            -RecoveryPasswordProtector | Out-Null
    } else {
        Write-Output "Recovery password protector already exists."
    }

# Refresh BitLocker information after configuring the recovery password protector
$BitLockerStatus = Get-BitLockerVolume -MountPoint $Drive
$RecoveryProtector = $BitLockerStatus.KeyProtector |
    Where-Object { $_.KeyProtectorType -eq "RecoveryPassword" } 

# if no Recovery Protector, then it failed to create one and do not proceed
if (-not $RecoveryProtector) {
    throw "Failed to create or retrieve BitLocker recovery password protector."
}

#back up all recovery password protectors to Active Directory if more than one exists
foreach ($Protector in $RecoveryProtector) {
    Backup-BitLockerKeyProtector `
        -MountPoint $Drive `
        -KeyProtectorId $Protector.KeyProtectorId `
        -ErrorAction Stop | Out-Null

        Write-Output "Successfully backed up recovery protector to Active Directory"
}



#Check whether TPM protector already exists
$KeyProtectorTPM = (Get-BitLockerVolume -MountPoint $Drive).KeyProtector | 
    Where-Object {$_.KeyProtectorType -eq "Tpm"}
    
if ($KeyProtectorTPM) {
    Write-Output "TPM protector already exists."
} else {
    Write-Output "No TPM protector found."
}


#Refresh BitLocker status and TPM protector information and then enable BitLocker if needed
$BitLockerStatus = Get-BitLockerVolume -MountPoint $Drive
$KeyProtectorTPM = $BitLockerStatus.KeyProtector |
    Where-Object { $_.KeyProtectorType -eq "Tpm" }


if ($BitLockerStatus.VolumeStatus -eq "FullyDecrypted") {
    Write-Output "Drive is not encrypted. Enabling Bitlocker."

    if ($KeyProtectorTPM) {
        #if TPM already exists but drive is currently decrypted
        throw "Drive is decrypted but already has a TPM protector. Manual review required." #stops the script here to review before proceeding

    } else {
        #if TPM does not exist and is currently decrypted
        Enable-Bitlocker `
            -MountPoint $Drive `
            -EncryptionMethod XtsAes256 `
            -UsedSpaceOnly `
            -TpmProtector `
            -ErrorAction Stop | Out-Null
    }
    
} elseif ($BitLockerStatus.VolumeStatus -eq "FullyEncrypted") {

    if (-not $KeyProtectorTPM) {
        Write-Output "Drive is fully encrypted but has no TPM protector. Adding one."

        Add-BitLockerKeyProtector `
            -MountPoint $Drive `
            -TpmProtector `$
            -ErrorAction Stop | Out-Null

    } else {
        Write-Output "Drive is already encrypted with a TPM protector."
    }
} else {
    throw "Unsupported BitLocker state: $($BitLockerStatus.VolumeStatus)."
}

# Verify final BitLocker status
$FinalStatus = Get-BitLockerVolume -MountPoint $Drive

if ($FinalStatus.ProtectionStatus -ne "On") {
    throw "BitLocker protection is not enabled on $ComputerName."
}

$FinalTPM = $FinalStatus.KeyProtector |
    Where-Object { $_.KeyProtectorType -eq "Tpm" }

if (-not $FinalTPM) {
    throw "No TPM protector found after BitLocker configuration."
}

$FinalRecovery = $FinalStatus.KeyProtector |
    Where-Object { $_.KeyProtectorType -eq "RecoveryPassword" }

if (-not $FinalRecovery) {
    throw "No recovery password protector found after BitLocker configuration."
}

if ($FinalStatus.VolumeStatus -notin @("FullyEncrypted", "EncryptionInProgress")) {
    throw "Unexpected BitLocker volume status: $($FinalStatus.VolumeStatus)"
}

Write-Output "Computer: $ComputerName"
Write-Output "Volume Status: $($FinalStatus.VolumeStatus)"
Write-Output "Protection Status: $($FinalStatus.ProtectionStatus)"
Write-Output "Encryption Percentage: $($FinalStatus.EncryptionPercentage)%"
Write-Output "BitLocker configuration completed successfully."