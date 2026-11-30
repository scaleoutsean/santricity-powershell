BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../santricity.psd1') -Force

    function New-TestCacheSample {
        param(
            [string]$ControllerId,
            [long]$Timestamp = 100,
            [long]$Counter = 20,
            [long]$Gauge = 1024
        )

        [pscustomobject]@{
            controllerId = $ControllerId
            statistics = [pscustomobject]@{
                timestamp = "$Timestamp"
                reads = "$Counter"
                readBlocks = "$Counter"
                writes = "$Counter"
                writeBlocks = "$Counter"
                fullCacheHits = "$Counter"
                fullCacheHitBlocks = "$Counter"
                partialCacheHits = "$Counter"
                partialCacheHitBlocks = "$Counter"
                completeCacheMiss = "$Counter"
                completeCacheMissBlocks = "$Counter"
                populateOnReads = "$Counter"
                populateOnReadBlocks = "$Counter"
                populateOnWrites = "$Counter"
                populateOnWriteBlocks = "$Counter"
                invalidates = "$Counter"
                recycles = "$Counter"
                availableBytes = "$Gauge"
                allocatedBytes = "$Gauge"
                populatedCleanBytes = "$Gauge"
                populatedDirtyBytes = "$Gauge"
            }
        }
    }
}

Describe 'New-SANtricityFlashCache' {
    BeforeEach {
        Mock Invoke-SANtricityRequest -ModuleName santricity {
            [pscustomobject]@{ id = 'cache-1'; name = 'SSD_Cache' }
        }
    }

    It 'Creates the current API payload with encryption <ExpectedEncryption>' -TestCases @(
        @{ Options = @{}; ExpectedEncryption = $false }
        @{ Options = @{ Encrypted = $false }; ExpectedEncryption = $false }
        @{ Options = @{ Encrypted = $true }; ExpectedEncryption = $true }
    ) {
        param($Options, $ExpectedEncryption)

        $result = New-SANtricityFlashCache -DiskDriveId 'drive-1','drive-2' @Options

        $result.id | Should -Be 'cache-1'
        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'POST' -and $Path -eq '/ssd-caches' -and
            $Body.Count -eq 4 -and $Body.name -eq 'SSD_Cache' -and
            $Body.driveIds -is [array] -and ($Body.driveIds -join ',') -eq 'drive-1,drive-2' -and
            $Body.enableExistingVolumes -eq $false -and
            $Body.enableSecurity -is [bool] -and $Body.enableSecurity -eq $ExpectedEncryption
        }
    }

    It 'Keeps a single drive as a JSON array' {
        New-SANtricityFlashCache -DiskDriveId 'drive-1' | Out-Null

        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 1 -Exactly -ParameterFilter {
            ($Body | ConvertTo-Json -Compress) -match '"driveIds":\["drive-1"\]'
        }
    }

    It 'Does not allocate drives with WhatIf' {
        $result = New-SANtricityFlashCache -DiskDriveId 'drive-1' -WhatIf

        $result | Should -BeNullOrEmpty
        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 0
    }

    It 'Rejects empty or blank drive selections before sending requests' {
        { New-SANtricityFlashCache -DiskDriveId @() } | Should -Throw
        { New-SANtricityFlashCache -DiskDriveId $null } | Should -Throw
        { New-SANtricityFlashCache -DiskDriveId 'drive-1','' } | Should -Throw
        { New-SANtricityFlashCache -DiskDriveId 'drive-1',' ' } | Should -Throw

        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 0
    }

    It 'Propagates creation errors' {
        Mock Invoke-SANtricityRequest -ModuleName santricity { throw 'Drive is already assigned' }

        { New-SANtricityFlashCache -DiskDriveId 'drive-1' } | Should -Throw '*already assigned*'
    }
}

Describe 'Get-SANtricityFlashCache with the current API' {
    BeforeEach {
        Mock Invoke-SANtricityRequest -ModuleName santricity {
            param($Path)
            switch ($Path) {
                '/ssd-caches' {
                    [pscustomobject]@{
                        id = 'cache-1'; name = 'SSD_Cache'
                        driveIds = @('drive-1'); cachedVolumesIds = @('volume-1')
                    }
                    [pscustomobject]@{
                        id = 'cache-2'; name = 'Other'
                        driveIds = @(); cachedVolumesIds = @()
                    }
                }
                '/volumes' { [pscustomobject]@{ id = 'volume-1'; name = 'Database' } }
                '/drives' {
                    [pscustomobject]@{
                        id = 'drive-1'
                        physicalLocation = [pscustomobject]@{ trayRef = 'tray-1'; slot = 2 }
                    }
                }
                default { throw "Unexpected path: $Path" }
            }
        }
    }

    It 'Filters current configuration objects by ID and name' {
        (Get-SANtricityFlashCache -Id 'cache-1').name | Should -Be 'SSD_Cache'
        (Get-SANtricityFlashCache -Name '^Other$').id | Should -Be 'cache-2'

        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 2 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Path -eq '/ssd-caches'
        }
    }

    It 'Resolves the new driveIds and cachedVolumesIds fields' {
        $cache = Get-SANtricityFlashCache -Id 'cache-1' -ResolveNames

        $cache.cachedVolumeNames | Should -Contain 'Database'
        $cache.driveNames | Should -Contain 'Tray:tray-1 Slot:2'
        $cache.driveIds | Should -Contain 'drive-1'
        $cache.cachedVolumesIds | Should -Contain 'volume-1'
    }
}

Describe 'Get-SANtricityFlashCacheStatistics with the current API' {
    BeforeEach {
        Mock Get-SANtricityFlashCache -ModuleName santricity {
            [pscustomobject]@{ id = 'cache-1' }
        }
        Mock Start-Sleep -ModuleName santricity {}
        $samples = @(
            New-TestCacheSample -ControllerId 'A'
            New-TestCacheSample -ControllerId 'B' -Counter 40 -Gauge 2048
        )
        Mock Invoke-SANtricityRequest -ModuleName santricity { $samples }
    }

    It 'Discovers the cache and returns numeric metrics for each controller' {
        $result = @(Get-SANtricityFlashCacheStatistics)

        $result.Count | Should -Be 2
        $result[0].controllerId | Should -Be 'A'
        $result[0].reads | Should -Be 20
        $result[0].reads | Should -BeOfType ([long])
        $result[1].controllerId | Should -Be 'B'
        $result[1].availableBytes | Should -Be 2048
        $result[1].intervalSeconds | Should -Be 0
        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Path -eq '/ssd-caches/cache-1/statistics'
        }
    }

    It 'Returns only gauges when requested and skips discovery with an explicit ID' {
        $result = @(Get-SANtricityFlashCacheStatistics -Id 'cache-2' -Gauges)

        $result[0].PSObject.Properties.Name | Should -Not -Contain 'reads'
        $result[0].availableBytes | Should -Be 1024
        Should -Invoke Get-SANtricityFlashCache -ModuleName santricity -Times 0
        Should -Invoke Invoke-SANtricityRequest -ModuleName santricity -Times 1 -Exactly -ParameterFilter {
            $Path -eq '/ssd-caches/cache-2/statistics'
        }
    }

    It 'Matches controllers across reordered samples and uses their elapsed seconds' {
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue($samples)
        $queue.Enqueue(@(
            New-TestCacheSample -ControllerId 'B' -Timestamp 110 -Counter 90
            New-TestCacheSample -ControllerId 'A' -Timestamp 105 -Counter 35
        ))
        Mock Invoke-SANtricityRequest -ModuleName santricity { $queue.Dequeue() }

        $result = @(Get-SANtricityFlashCacheStatistics -Counters -Interval 2)

        $result[0].readsPerSecond | Should -Be 3
        $result[0].intervalSeconds | Should -Be 5
        $result[1].readsPerSecond | Should -Be 5
        $result[1].intervalSeconds | Should -Be 10
        $result[0].PSObject.Properties.Name | Should -Not -Contain 'reads'
        $result[0].PSObject.Properties.Name | Should -Not -Contain 'availableBytes'
        Should -Invoke Start-Sleep -ModuleName santricity -Times 1 -Exactly -ParameterFilter { $Seconds -eq 2 }
    }

    It 'Uses the final gauge sample with an interval' {
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue(@(New-TestCacheSample -ControllerId 'A'))
        $queue.Enqueue(@(New-TestCacheSample -ControllerId 'A' -Timestamp 105 -Gauge 4096))
        Mock Invoke-SANtricityRequest -ModuleName santricity { $queue.Dequeue() }

        $result = Get-SANtricityFlashCacheStatistics -Gauges -Interval 2

        $result.availableBytes | Should -Be 4096
        $result.timestamp | Should -Be '105'
    }

    It 'Propagates a failed second sample rather than returning stale metrics' {
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue($samples)
        Mock Invoke-SANtricityRequest -ModuleName santricity {
            if ($queue.Count -eq 0) { throw 'Controller unavailable' }
            $queue.Dequeue()
        }

        { Get-SANtricityFlashCacheStatistics -Interval 2 } | Should -Throw '*Controller unavailable*'
    }

    It 'Rejects empty statistics rather than returning success without samples' {
        Mock Invoke-SANtricityRequest -ModuleName santricity {}

        { Get-SANtricityFlashCacheStatistics } | Should -Throw '*No statistics returned*'
    }

    It 'Rejects missing metrics rather than reporting them as zero' {
        $samples[0].statistics.PSObject.Properties.Remove('reads')

        { Get-SANtricityFlashCacheStatistics -Counters } | Should -Throw "*Missing statistic 'reads'*"
    }

    It 'Rejects mismatched controllers instead of calculating unrelated rates' {
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue($samples)
        $queue.Enqueue(@(
            New-TestCacheSample -ControllerId 'C' -Timestamp 105
            New-TestCacheSample -ControllerId 'B' -Timestamp 105
        ))
        Mock Invoke-SANtricityRequest -ModuleName santricity { $queue.Dequeue() }

        { Get-SANtricityFlashCacheStatistics -Interval 2 } | Should -Throw '*Missing or ambiguous*'
    }

    It 'Rejects non-advancing timestamps and reset counters' -TestCases @(
        @{ Timestamp = 100; Counter = 30; Message = '*timestamps did not advance*' }
        @{ Timestamp = 105; Counter = 10; Message = '*reset*' }
    ) {
        param($Timestamp, $Counter, $Message)

        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue(@(New-TestCacheSample -ControllerId 'A'))
        $queue.Enqueue(@(New-TestCacheSample -ControllerId 'A' -Timestamp $Timestamp -Counter $Counter))
        Mock Invoke-SANtricityRequest -ModuleName santricity { $queue.Dequeue() }

        { Get-SANtricityFlashCacheStatistics -Counters -Interval 2 } | Should -Throw $Message
    }
}
