# RDS / Hyper-V server handover scripts

Run PowerShell as an administrator from a management server that can reach the target servers through PowerShell remoting.

## 1. Collect the server data

Collect the local server:

```powershell
.\Get-ServerHandoverData.ps1 -OutputPath C:\Server-Handover-Data
```

Collect several remote servers:

```powershell
$servers = 'RDS01', 'RDS02', 'HV01', 'HV02'
.\Get-ServerHandoverData.ps1 -ComputerName $servers -OutputPath C:\Server-Handover-Data
```

If the current Windows account does not have access, supply a credential:

```powershell
$credential = Get-Credential
.\Get-ServerHandoverData.ps1 -ComputerName $servers -Credential $credential -OutputPath C:\Server-Handover-Data
```

The collector creates CSV files for the server summary, processors, disks, installed roles/features, network interfaces/IP settings, RDS Web Access URLs/certificates, and any collection errors.

## 2. Build the handover document

```powershell
.\New-ServerHandoverReport.ps1 `
  -DataPath C:\Server-Handover-Data `
  -OutputFile C:\Server-Handover\RDS-HyperV-Server-Handover.html `
  -PreparedBy 'Your Name'
```

Open the resulting HTML file in a browser. It is formatted for printing, so it can also be printed to PDF.

## Notes

- Windows PowerShell 5.1 or later is recommended.
- Remote collection requires PowerShell remoting (WinRM), firewall access, and administrator rights on each target.
- Installed roles/features are collected on Windows Server systems that provide the `ServerManager` module.
- NIC information includes MAC address, status, speed, VLAN, DHCP state, IPv4/IPv6 addresses, gateway, and IPv4 DNS servers.
- If the RDS Web Access role is installed, `RDSWebAccess.csv` includes the IIS `/RDWeb` URL and HTTPS certificate details. Reading the private key is not required.
- The HTML report contains a clickable server index and a link back to the index in each server section.
