<#
    Lab connection configuration.

    Fill in the placeholders once the VMs and the tenant exist. Connect-Lab.ps1
    refuses to run while any CHANGEME value remains, rather than failing later
    with something unhelpful.

    NO SECRETS IN THIS FILE. It is safe to keep in the repo.
    Credentials live in DPAPI-encrypted files under %LOCALAPPDATA%\ExchangeMigrationLab,
    written by Save-LabCredential.ps1. The certificate private key stays in
    Cert:\CurrentUser\My.
#>
@{

    # ---------------------------------------------------------------------
    # On-premises Exchange (hybrid lab)
    # ---------------------------------------------------------------------
    OnPrem = @{
        # FQDN of the Exchange server as this workstation resolves it.
        # Internal name is fine if you are on the same network; otherwise use
        # the external name you publish for MRS Proxy.
        ExchangeFqdn   = 'CHANGEME-exch01.lab.example.com'

        # http for an internal, same-LAN connection; https if you are crossing
        # an untrusted network. https requires a cert the workstation trusts.
        Scheme         = 'http'

        # Kerberos  - workstation can reach the KDC and resolve the domain.
        # Negotiate - non-domain-joined workstation; needs TrustedHosts (see README).
        # Basic     - last resort, HTTPS ONLY, and Basic must be enabled on the
        #             PowerShell virtual directory.
        Authentication = 'Kerberos'

        # NetBIOS domain, used only to label the stored credential.
        DomainNetbios  = 'CHANGEME-LAB'

        # Cmdlet prefix. Runbook 02 and reference/connecting.md assume 'OnPrem'.
        Prefix         = 'OnPrem'

        # Reuse a disconnected session between runs instead of building a new
        # one each time. Saves several seconds per invocation.
        ReuseSession   = $true
        SessionName    = 'MigrationLabOnPrem'
    }

    # ---------------------------------------------------------------------
    # Exchange Online / Entra (the E5 trial tenant)
    # ---------------------------------------------------------------------
    Cloud = @{
        # <tenant>.onmicrosoft.com
        Organization         = 'CHANGEME-labtenant.onmicrosoft.com'

        # Directory (tenant) ID from the app registration.
        TenantId             = 'CHANGEME-00000000-0000-0000-0000-000000000000'

        # Application (client) ID of the read-only discovery app.
        AppId                = 'CHANGEME-00000000-0000-0000-0000-000000000000'

        # Thumbprint of the cert in Cert:\CurrentUser\My.
        # Already generated: CHANGEME-your-cert-thumbprint
        CertThumbprint       = 'CHANGEME-your-cert-thumbprint'

        # Leave empty for an unprefixed EXO session, which is what runbook 02
        # assumes for hybrid. Set Src/Tgt only for cross-tenant work.
        Prefix               = ''

        # Read from the tenant with Get-AcceptedDomain once Exchange is live;
        # do not guess it. Used by Get-UpnInventory.ps1 -TargetDeliveryDomain.
        TargetDeliveryDomain = 'CHANGEME-labtenant.mail.onmicrosoft.com'
    }

    # ---------------------------------------------------------------------
    # Cross-tenant pair. Ignored unless -Mode CrossTenant.
    # Fill in when the migration add-on is purchased.
    # ---------------------------------------------------------------------
    CrossTenant = @{
        Enabled = $false

        Source = @{
            Organization   = 'CHANGEME-source.onmicrosoft.com'
            TenantId       = 'CHANGEME'
            AppId          = 'CHANGEME'
            CertThumbprint = 'CHANGEME'
            Prefix         = 'Src'
        }
        Target = @{
            Organization   = 'CHANGEME-target.onmicrosoft.com'
            TenantId       = 'CHANGEME'
            AppId          = 'CHANGEME'
            CertThumbprint = 'CHANGEME'
            Prefix         = 'Tgt'
        }
    }

    # ---------------------------------------------------------------------
    # Where evidence CSVs land. Dated subfolder per run.
    # ---------------------------------------------------------------------
    EvidenceRoot = 'CHANGEME-<your-evidence-root>'
}
