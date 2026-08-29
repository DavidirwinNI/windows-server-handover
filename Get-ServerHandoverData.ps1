[CmdletBinding()]
param(
    [Parameter(ValueFromPipeline, ValueFromPipelineByPropertyName)]
    [Alias('Name', 'Server')]
    [string[]]$ComputerName = @($env:COMPUTERNAME),

    [Parameter()]
    [string]$OutputPath = (Join-Path $PWD 'Server-Handover-Data'),

    [Parameter()]
    [pscredential]$Credential
)

begin {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $allComputers = [System.Collections.Generic.List[string]]::new()

    $collector = {
        $ErrorActionPreference = 'Stop'
        $computer = $env:COMPUTERNAME
        $collectedAt = (Get-Date).ToString('o')

        $cs = Get-CimInstance Win32_ComputerSystem
        $os = Get-CimInstance Win32_OperatingSystem
        $bios = Get-CimInstance Win32_BIOS
        $processors = @(Get-CimInstance Win32_Processor)
        $memory = @(Get-CimInstance Win32_PhysicalMemory)

        $summary = [pscustomobject]@{
            ComputerName       = $computer
            CollectedAt        = $collectedAt
            Manufacturer       = $cs.Manufacturer
            Model              = $cs.Model
            SerialNumber       = $bios.SerialNumber
            Domain             = $cs.Domain
            IsDomainJoined     = $cs.PartOfDomain
            OperatingSystem    = $os.Caption
            OSVersion          = $os.Version
            OSBuild            = $os.BuildNumber
            InstallDate        = $os.InstallDate
            LastBootTime       = $os.LastBootUpTime
            SystemType         = $cs.SystemType
            LogicalProcessors  = $cs.NumberOfLogicalProcessors
            ProcessorSockets   = $processors.Count
            MemoryGB           = [math]::Round(($memory | Measure-Object Capacity -Sum).Sum / 1GB, 2)
            WindowsDirectory   = $os.WindowsDirectory
            TimeZone           = (Get-TimeZone).Id
            PowerShellVersion  = $PSVersionTable.PSVersion.ToString()
        }

        $cpu = foreach ($item in $processors) {
            [pscustomobject]@{
                ComputerName       = $computer
                Socket             = $item.SocketDesignation
                Name               = $item.Name
                Manufacturer       = $item.Manufacturer
                Cores              = $item.NumberOfCores
                LogicalProcessors  = $item.NumberOfLogicalProcessors
                MaxClockMHz        = $item.MaxClockSpeed
            }
        }

        $disks = foreach ($disk in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType = 3')) {
            [pscustomobject]@{
                ComputerName = $computer
                Drive        = $disk.DeviceID
                VolumeName   = $disk.VolumeName
                FileSystem   = $disk.FileSystem
                SizeGB       = [math]::Round($disk.Size / 1GB, 2)
                FreeGB       = [math]::Round($disk.FreeSpace / 1GB, 2)
                FreePercent  = if ($disk.Size) { [math]::Round(($disk.FreeSpace / $disk.Size) * 100, 1) } else { 0 }
            }
        }

        $roles = @()
        if (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue) {
            $roles = foreach ($feature in @(Get-WindowsFeature | Where-Object Installed)) {
                [pscustomobject]@{
                    ComputerName = $computer
                    Type         = if ($feature.FeatureType) { $feature.FeatureType } else { 'Feature' }
                    Name         = $feature.Name
                    DisplayName  = $feature.DisplayName
                    InstallState = $feature.InstallState
                }
            }
        }

        $rdsWeb = @()
        $hasRdsWebRole = @($roles | Where-Object Name -eq 'RDS-Web-Access').Count -gt 0
        if ($hasRdsWebRole -and (Get-Module -ListAvailable -Name WebAdministration)) {
            try {
                Import-Module WebAdministration -ErrorAction Stop
                $rdWebSites = @(
                    Get-Website -ErrorAction Stop | Where-Object {
                        $siteName = $_.Name
                        @(Get-WebApplication -Site $siteName -ErrorAction SilentlyContinue |
                            Where-Object Path -eq '/RDWeb').Count -gt 0
                    }
                )

                foreach ($site in $rdWebSites) {
                    $bindings = @(Get-WebBinding -Name $site.Name -ErrorAction SilentlyContinue |
                        Where-Object protocol -in @('http', 'https'))

                    foreach ($binding in $bindings) {
                        $parts = @($binding.bindingInformation -split ':', 3)
                        $port = if ($parts.Count -ge 2) { $parts[1] } else { '' }
                        $hostHeader = if ($parts.Count -ge 3) { $parts[2] } else { '' }
                        $urlHost = $hostHeader
                        if ([string]::IsNullOrWhiteSpace($urlHost)) {
                            $urlHost = if ($cs.PartOfDomain -and $cs.Domain) {
                                "$($cs.DNSHostName).$($cs.Domain)"
                            } else {
                                $cs.DNSHostName
                            }
                        }

                        $defaultPort = ($binding.protocol -eq 'https' -and $port -eq '443') -or
                            ($binding.protocol -eq 'http' -and $port -eq '80')
                        $portText = if ($defaultPort -or [string]::IsNullOrWhiteSpace($port)) { '' } else { ":$port" }
                        $url = "$($binding.protocol)://$urlHost$portText/RDWeb"

                        $certificate = $null
                        $thumbprint = ''
                        $certificateStore = ''
                        if ($binding.protocol -eq 'https' -and $binding.certificateHash) {
                            if ($binding.certificateHash -is [byte[]]) {
                                $thumbprint = ([System.BitConverter]::ToString($binding.certificateHash) -replace '-', '')
                            } else {
                                $thumbprint = ($binding.certificateHash.ToString() -replace '[^A-Fa-f0-9]', '')
                            }
                            $certificateStore = if ($binding.PSObject.Properties['certificateStoreName'] -and
                                $binding.certificateStoreName) { $binding.certificateStoreName } else { 'My' }
                            $certificate = Get-Item "Cert:\LocalMachine\$certificateStore\$thumbprint" -ErrorAction SilentlyContinue
                        }

                        $certificateStatus = if ($binding.protocol -ne 'https') {
                            'Not applicable (HTTP binding)'
                        } elseif ($null -eq $certificate) {
                            'Certificate not found'
                        } elseif ($certificate.NotAfter -lt (Get-Date)) {
                            'Expired'
                        } elseif ($certificate.NotBefore -gt (Get-Date)) {
                            'Not yet valid'
                        } else {
                            'Valid'
                        }

                        $rdsWeb += [pscustomobject]@{
                            ComputerName        = $computer
                            SiteName            = $site.Name
                            URL                 = $url
                            Protocol            = $binding.protocol.ToUpperInvariant()
                            Binding             = $binding.bindingInformation
                            CertificateInstalled = ($null -ne $certificate)
                            CertificateStatus   = $certificateStatus
                            CertificateSubject  = if ($certificate) { $certificate.Subject } else { '' }
                            CertificateIssuer   = if ($certificate) { $certificate.Issuer } else { '' }
                            CertificateThumbprint = $thumbprint
                            CertificateStore    = $certificateStore
                            CertificateValidFrom = if ($certificate) { $certificate.NotBefore } else { $null }
                            CertificateExpires  = if ($certificate) { $certificate.NotAfter } else { $null }
                            DaysUntilExpiry      = if ($certificate) { [math]::Floor(($certificate.NotAfter - (Get-Date)).TotalDays) } else { $null }
                        }
                    }
                }

                if ($rdWebSites.Count -eq 0) {
                    $rdsWeb += [pscustomobject]@{
                        ComputerName = $computer; SiteName = ''; URL = ''; Protocol = ''; Binding = ''
                        CertificateInstalled = $false; CertificateStatus = 'RDS Web Access role installed, but no /RDWeb IIS application was found'
                        CertificateSubject = ''; CertificateIssuer = ''; CertificateThumbprint = ''
                        CertificateStore = ''
                        CertificateValidFrom = $null; CertificateExpires = $null; DaysUntilExpiry = $null
                    }
                }
            }
            catch {
                $rdsWeb = @([pscustomobject]@{
                    ComputerName = $computer; SiteName = ''; URL = ''; Protocol = ''; Binding = ''
                    CertificateInstalled = $false; CertificateStatus = "Could not inspect IIS: $($_.Exception.Message)"
                    CertificateSubject = ''; CertificateIssuer = ''; CertificateThumbprint = ''
                    CertificateStore = ''
                    CertificateValidFrom = $null; CertificateExpires = $null; DaysUntilExpiry = $null
                })
            }
        }

        $nics = @(
        if (Get-Command Get-NetAdapter -ErrorAction SilentlyContinue) {
            foreach ($adapter in @(Get-NetAdapter -IncludeHidden:$false | Sort-Object ifIndex)) {
                # Some virtual, filter, disconnected, or management adapters do not
                # have a matching MSFT_NetIPInterface. Query each IP component
                # independently so such an adapter cannot abort the whole inventory.
                $ipv4Objects = @()
                $ipv6Objects = @()
                $gatewayObjects = @()
                $dnsObjects = @()
                $ipInterface = $null

                try { $ipv4Objects = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction Stop) } catch {}
                try { $ipv6Objects = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv6 -ErrorAction Stop) } catch {}
                try { $gatewayObjects = @(Get-NetRoute -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop) } catch {}
                try { $dnsObjects = @(Get-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction Stop) } catch {}
                try { $ipInterface = Get-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction Stop | Select-Object -First 1 } catch {}

                $ipv4 = @($ipv4Objects | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join '; '
                $ipv6 = @($ipv6Objects | Where-Object PrefixOrigin -ne 'WellKnown' | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join '; '
                $gateways = @($gatewayObjects | Select-Object -ExpandProperty NextHop -Unique) -join '; '
                $dns = @($dnsObjects | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ } | Select-Object -Unique) -join '; '
                $dhcp = if ($null -ne $ipInterface) { $ipInterface.Dhcp } else { 'N/A' }
                $vlanId = if ($adapter.PSObject.Properties['VlanID']) { $adapter.VlanID } else { $null }

                [pscustomobject]@{
                    ComputerName = $computer
                    Interface    = $adapter.Name
                    Description  = $adapter.InterfaceDescription
                    Status       = $adapter.Status
                    MacAddress   = $adapter.MacAddress
                    LinkSpeed    = $adapter.LinkSpeed
                    VlanID       = $vlanId
                    DHCP         = $dhcp
                    IPv4         = $ipv4
                    IPv6         = $ipv6
                    Gateway      = $gateways
                    DNSServers   = $dns
                }
            }
        }
        )

        [pscustomobject]@{
            Summary = @($summary)
            CPU     = @($cpu)
            Disks   = @($disks)
            Roles   = @($roles)
            NICs    = @($nics)
            RDSWeb  = @($rdsWeb)
        }
    }

    $results = @{
        Summary = [System.Collections.Generic.List[object]]::new()
        CPU     = [System.Collections.Generic.List[object]]::new()
        Disks   = [System.Collections.Generic.List[object]]::new()
        Roles   = [System.Collections.Generic.List[object]]::new()
        NICs    = [System.Collections.Generic.List[object]]::new()
        RDSWeb  = [System.Collections.Generic.List[object]]::new()
        Errors  = [System.Collections.Generic.List[object]]::new()
    }
}

process {
    foreach ($computer in $ComputerName) {
        if (-not [string]::IsNullOrWhiteSpace($computer)) {
            $allComputers.Add($computer.Trim())
        }
    }
}

end {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

    foreach ($computer in ($allComputers | Sort-Object -Unique)) {
        Write-Host "Collecting server information from $computer ..." -ForegroundColor Cyan
        try {
            $isLocal = $computer -in @('.', 'localhost', $env:COMPUTERNAME)
            if ($isLocal) {
                $collectorOutput = @(& $collector)
            }
            else {
                $invokeParams = @{ ComputerName = $computer; ScriptBlock = $collector; ErrorAction = 'Stop' }
                if ($Credential) { $invokeParams.Credential = $Credential }
                $collectorOutput = @(Invoke-Command @invokeParams)
            }

            # Select the structured payload and ignore any incidental output that a
            # Windows cmdlet or third-party provider may have written to the pipeline.
            $data = $collectorOutput |
                Where-Object { $null -ne $_.PSObject.Properties['Summary'] } |
                Select-Object -Last 1

            if ($null -eq $data) {
                throw 'The collector did not return a structured server inventory payload.'
            }

            foreach ($category in @('Summary', 'CPU', 'Disks', 'Roles', 'NICs', 'RDSWeb')) {
                foreach ($row in @($data.$category)) {
                    $results[$category].Add($row)
                }
            }
        }
        catch {
            Write-Warning "Could not collect $computer`: $($_.Exception.Message)"
            $results.Errors.Add([pscustomobject]@{
                ComputerName = $computer
                CollectedAt  = (Get-Date).ToString('o')
                Error        = $_.Exception.Message
            })
        }
    }

    $fileMap = @{
        Summary = 'ServerSummary.csv'
        CPU     = 'Processors.csv'
        Disks   = 'Disks.csv'
        Roles   = 'InstalledRolesAndFeatures.csv'
        NICs    = 'NetworkInterfaces.csv'
        RDSWeb  = 'RDSWebAccess.csv'
        Errors  = 'CollectionErrors.csv'
    }

    foreach ($category in $fileMap.Keys) {
        $csvPath = Join-Path $OutputPath $fileMap[$category]
        if ($results[$category].Count -gt 0) {
            $results[$category] | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
        }
        elseif (Test-Path $csvPath) {
            # Do not leave data or errors from an earlier run in the output set.
            Remove-Item -LiteralPath $csvPath -Force
        }
    }

    Write-Host "CSV files saved to: $((Resolve-Path $OutputPath).Path)" -ForegroundColor Green
}
