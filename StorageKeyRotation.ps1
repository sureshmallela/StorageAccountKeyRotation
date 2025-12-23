param(
    [int]$thresholdDays = 30,
    [string]$outputFile = "Storage_KeyRotationReport.csv",

    # Your Logic App HTTP trigger URL
    [string]$logicAppUrl = "https://prod-01.westus2.logic.azure.com:443/workflows/62ad9722748b4629a1a3276299adcda1/triggers/When_an_HTTP_request_is_received/paths/invoke?api-version=2016-10-01&sp=%2Ftriggers%2FWhen_an_HTTP_request_is_received%2Frun&sv=1.0&sig=exxnoUthUcg_bp32zwf0i6XjhM-Q0uj5J1iWRvYI4AY"
)

Write-Output "Starting key rotation report..."

# Login using Managed Identity
try {
    Connect-AzAccount -Identity | Out-Null
    Write-Output "Connected using Managed Identity."
}
catch {
    Write-Output "ERROR: Failed to connect using Managed Identity."
    throw
}

# Get only ENABLED subscriptions
$subscriptions = Get-AzSubscription | Where-Object { $_.State -eq "Enabled" }

Write-Output "Found $($subscriptions.Count) ENABLED subscriptions to process."

$report = @()

foreach ($sub in $subscriptions) {

    Write-Output "-------------------------------"
    Write-Output "Processing subscription: $($sub.Name) ($($sub.Id))"
    Write-Output "State: $($sub.State)"
    Write-Output "-------------------------------"

    try {
        Set-AzContext -SubscriptionId $sub.Id -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Output "FAILED to set context for subscription: $($sub.Id). Skipping."
        continue
    }

    $storageAccounts = Get-AzStorageAccount

    foreach ($account in $storageAccounts) {

        Write-Output "Checking Storage Account: $($account.StorageAccountName)"

        $keys = Get-AzStorageAccountKey -ResourceGroupName $account.ResourceGroupName -Name $account.StorageAccountName

        foreach ($key in $keys) {

            if ($key.CreationTime) {
                $ageDays = (New-TimeSpan -Start $key.CreationTime -End (Get-Date)).Days
            }
            else {
                $ageDays = "Unknown"
            }

            $status = if ($ageDays -ne "Unknown" -and $ageDays -gt $thresholdDays) {
                "Needs Rotation"
            }
            else {
                "ok"
            }

            $report += [PSCustomObject]@{
                SubscriptionId      = $sub.Id
                SubscriptionName    = $sub.Name
                StorageAccountName  = $account.StorageAccountName
                ResourceGroup       = $account.ResourceGroupName
                Location            = $account.Location
                KeyName             = $key.KeyName
                CreationTime        = $key.CreationTime
                AgeInDays           = $ageDays
                Status              = $status
            }
        }
    }
}

#Write-Output "Total rows in report: $($report.Count)"

# Filter only keys that need rotation
$needsRotation = $report | Where-Object { $_.Status -eq "Needs Rotation" }

Write-Output "Total rows needing rotation: $($needsRotation.Count)"

# Build an HTML table for email body
if ($needsRotation.Count -gt 0) {
    $tableData = $needsRotation |
        Select-Object SubscriptionName, StorageAccountName, ResourceGroup, Location, KeyName, AgeInDays, Status

    $htmlTable = $tableData | ConvertTo-Html -Fragment | Out-String
}
else {
    $htmlTable = "<p><b>No keys currently exceed the rotation threshold ($thresholdDays days).</b></p>"
}

# Wrap with some header text
$htmlBody = @"
<h2>Storage Account Access Key Rotation Report</h2>
<p>Generated on: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")</p>
<p>Total keys needing rotation: $($needsRotation.Count)</p>
<style>
  table, th, td { border: 1px solid #ccc; border-collapse: collapse; padding: 4px; font-size: 12px; }
  th { background-color: #f2f2f2; }
</style>
$htmlTable
"@


# ==============================
# Send HTML to Logic App
# ==============================

if ([string]::IsNullOrWhiteSpace($logicAppUrl)) {
    Write-Output "No Logic App URL provided. Skipping Logic App call."
}
else {
    try {
        Write-Output "Sending HTML report to Logic App..."

        $payload = @{
            htmlBody  = $htmlBody
            rowCount  = $report.Count
            generated = (Get-Date).ToString("o")
        }

        $jsonBody = $payload | ConvertTo-Json -Depth 5

        $response = Invoke-RestMethod -Method Post -Uri $logicAppUrl -Body $jsonBody -ContentType 'application/json'

        Write-Output "Logic App call completed."
        if ($response) {
            Write-Output "Logic App response: $($response | Out-String)"
        }
    }
    catch {
        Write-Output "ERROR calling Logic App: $($_.Exception.Message)"
        throw
    }
}

Write-Output "SCRIPT COMPLETED SUCCESSFULLY."
