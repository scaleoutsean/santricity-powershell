<#
.SYNOPSIS
Gets statistics for the SSD Flash Cache.

.DESCRIPTION
Retrieves counters and gauge statistics for the read-only cache layer, such as cache hits, misses, IOPS, and populated bytes.
Uses the SANtricity 12.1x /ssd-caches/{id}/statistics endpoint.
Returns one object per controller, identified by controllerId.

.PARAMETER Id
The SSD cache ID to retrieve statistics for. If not provided, the cmdlet will
automatically query the system for an existing SSD cache and use its ID.

.PARAMETER Gauges
Include gauge metrics (absolute values: availableBytes, allocatedBytes, populatedCleanBytes, populatedDirtyBytes). 
If neither -Gauges nor -Counters is specified, all metrics are returned.

.PARAMETER Counters
Include counter metrics (cumulative values: reads, writes, hits, misses, etc).
If neither -Gauges nor -Counters is specified, all metrics are returned.

.PARAMETER Interval
If specified alongside counters, the cmdlet will sleep for the specified duration (in seconds) and calculate the per-second rate of the counters. Gauges will just reflect the final sampled state.

.EXAMPLE
Get-SANtricityFlashCacheStatistics -Gauges

.EXAMPLE
Get-SANtricityFlashCacheStatistics -Counters -Interval 10
#>
function Get-SANtricityFlashCacheStatistics {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true)]
        [Alias('flashCacheRef')]
        [string]$Id,

        [Parameter()]
        [switch]$Gauges,

        [Parameter()]
        [switch]$Counters,

        [Parameter()]
        [ValidateRange(1, 3600)]
        [int]$Interval
    )

    process {
        if (-not $Id) {
            Write-Verbose "Flash Cache ID not provided. Querying system for existing Flash Cache..."
            $cache = Get-SANtricityFlashCache | Select-Object -First 1
            if (-not $cache) {
                Write-Warning "No Flash Cache found on the current storage system."
                return
            }
            $Id = $cache.id
        }

        # If neither explicitly given, default to both
        $returnGauges = $Gauges.IsPresent -or (-not $Gauges.IsPresent -and -not $Counters.IsPresent)
        $returnCounters = $Counters.IsPresent -or (-not $Gauges.IsPresent -and -not $Counters.IsPresent)

        $gaugeNames = @('availableBytes', 'allocatedBytes', 'populatedCleanBytes', 'populatedDirtyBytes')
        $counterNames = @('reads', 'readBlocks', 'writes', 'writeBlocks', 'fullCacheHits', 
            'fullCacheHitBlocks', 'partialCacheHits', 'partialCacheHitBlocks', 'completeCacheMiss', 
            'completeCacheMissBlocks', 'populateOnReads', 'populateOnReadBlocks', 'populateOnWrites', 
            'populateOnWriteBlocks', 'invalidates', 'recycles')

        $path = "/ssd-caches/$Id/statistics"

        Write-Verbose "Querying initial statistics for Flash Cache ID: $Id"
        $samples1 = @(Invoke-SANtricityRequest -Method GET -Path $path -ErrorAction Stop)
        if ($samples1.Count -eq 0) {
            throw "No statistics returned for SSD cache '$Id'."
        }

        $samples2 = $samples1
        if ($Interval -gt 0) {
            Write-Verbose "Sleeping for $Interval seconds to calculate counter rates..."
            Start-Sleep -Seconds $Interval
            $samples2 = @(Invoke-SANtricityRequest -Method GET -Path $path -ErrorAction Stop)
            if ($samples2.Count -ne $samples1.Count) {
                throw "Controller statistics changed between samples for SSD cache '$Id'. Retry the request."
            }
        }

        foreach ($sample1 in $samples1) {
            if ([string]::IsNullOrWhiteSpace($sample1.controllerId) -or $null -eq $sample1.statistics) {
                throw "Invalid controller statistics returned for SSD cache '$Id'."
            }

            $matchingSamples = @($samples2 | Where-Object { $_.controllerId -eq $sample1.controllerId })
            if ($matchingSamples.Count -ne 1 -or $null -eq $matchingSamples[0].statistics) {
                throw "Missing or ambiguous statistics for controller '$($sample1.controllerId)' on SSD cache '$Id'."
            }

            $stats1 = $sample1.statistics
            $stats2 = $matchingSamples[0].statistics
            if ($null -eq $stats1.timestamp -or $null -eq $stats2.timestamp) {
                throw "Missing statistics timestamp for controller '$($sample1.controllerId)'."
            }
            $actualInterval = 0
            if ($Interval -gt 0) {
                $actualInterval = [long]$stats2.timestamp - [long]$stats1.timestamp
                if ($actualInterval -le 0) {
                    throw "Statistics timestamps did not advance for controller '$($sample1.controllerId)'. Retry with a longer interval."
                }
            }

            $resultObj = [ordered]@{
                controllerId = $sample1.controllerId
                timestamp = $stats2.timestamp
                intervalSeconds = $actualInterval
            }

            if ($returnGauges) {
                foreach ($g in $gaugeNames) {
                    if ($null -eq $stats2.$g) {
                        throw "Missing statistic '$g' for controller '$($sample1.controllerId)'."
                    }
                    $resultObj[$g] = [long]$stats2.$g
                }
            }

            if ($returnCounters) {
                foreach ($c in $counterNames) {
                    if ($null -eq $stats1.$c -or $null -eq $stats2.$c) {
                        throw "Missing statistic '$c' for controller '$($sample1.controllerId)'."
                    }
                    if ($Interval -gt 0) {
                        $diff = [long]$stats2.$c - [long]$stats1.$c
                        if ($diff -lt 0) {
                            throw "Counter '$c' reset for controller '$($sample1.controllerId)'. Retry the request."
                        }
                        $resultObj["$($c)PerSecond"] = [math]::Round($diff / $actualInterval, 2)
                    } else {
                        $resultObj[$c] = [long]$stats1.$c
                    }
                }
            }

            [PSCustomObject]$resultObj
        }
    }
}
