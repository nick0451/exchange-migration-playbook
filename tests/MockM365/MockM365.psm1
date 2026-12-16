<#
    MockM365 - stub Exchange Online / Microsoft Graph cmdlets for testing the
    discovery scripts without a tenant.

    This module defines prefixed EXO cmdlets (Get-SrcMailbox, Get-TgtRecipient, ...)
    and the Graph cmdlets the discovery scripts call, backed by fixture data that
    deliberately contains the failure modes the playbook exists to catch:

      - an accidental mailbox in the target tenant (split-brain)      -> F3, F6
      - a mailbox with no routing address (hybrid gate)               -> F13
      - a mailbox with an empty ExchangeGuid                          -> F7
      - a user with NO interactive sign-in but recent non-interactive -> F31
      - a user with no sign-in data at all                            -> F32
      - a group-assigned licence                                      -> F22
      - a mailbox on litigation hold (preserve fork)                  -> F23
      - a >100 GB mailbox, and a mailbox with no LegacyExchangeDN     -> F8, sizing

    Nothing here talks to a network. Import it, run a discovery script, inspect
    the output.
#>

Set-StrictMode -Off

# ---------------------------------------------------------------------------
# Scenario switches - tests flip these to exercise the STOP conditions.
# ---------------------------------------------------------------------------
$script:MockConfig = @{
    GraphScopes       = @('User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All')
    GraphTenantId     = 'aaaaaaaa-1111-2222-3333-444444444444'
    GraphAccount      = 'admin@targettenant.onmicrosoft.com'
    SyncEnabled       = $true
    LastSyncHoursAgo  = 0.5      # raise above 3 to trigger the stale-sync STOP
    SuppressSignIn    = $false   # $true = every user returns null signInActivity (F32)
}

function Set-MockScenario {
    <#  .SYNOPSIS  Override a scenario switch, e.g. Set-MockScenario -LastSyncHoursAgo 9  #>
    [CmdletBinding()]
    param(
        [string[]] $GraphScopes,
        [nullable[bool]] $SyncEnabled,
        [nullable[double]] $LastSyncHoursAgo,
        [nullable[bool]] $SuppressSignIn
    )
    foreach ($k in $PSBoundParameters.Keys) { $script:MockConfig[$k] = $PSBoundParameters[$k] }
}

function Reset-MockScenario {
    $script:MockConfig.GraphScopes      = @('User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All')
    $script:MockConfig.SyncEnabled      = $true
    $script:MockConfig.LastSyncHoursAgo = 0.5
    $script:MockConfig.SuppressSignIn   = $false
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function New-SizeString {
    param([int64] $Bytes)
    '{0:N2} GB ({1:N0} bytes)' -f ($Bytes / 1GB), $Bytes
}

$script:Now = Get-Date

function New-MockMailbox {
    param(
        [string] $Tenant, [string] $Display, [string] $Alias,
        [string] $Upn, [string] $Smtp, [string] $Type = 'UserMailbox',
        [string] $ExchangeGuid, [string] $ArchiveGuid = '00000000-0000-0000-0000-000000000000',
        [string] $ArchiveState = 'None',
        [string[]] $ExtraAddresses = @(), [string] $LegacyDn = $null,
        [int] $ItemCount = 0, [int64] $Bytes = 0,
        [bool] $Litigation = $false, [string[]] $InPlaceHolds = @(),
        [bool] $DirSynced = $false, [datetime] $Created = $script:Now.AddYears(-3),
        [bool] $PolicyEnabled = $true, [string] $ExternalAddress = $null,
        [int] $FolderCount = 12
    )

    $addrs = @("SMTP:$Smtp") + $ExtraAddresses
    if ($LegacyDn) { $addrs += "X500:$LegacyDn" }

    [pscustomobject]@{
        PSTypeName                    = 'Mock.Mailbox'
        Tenant                        = $Tenant
        Identity                      = $Smtp
        Name                          = $Alias
        DisplayName                   = $Display
        Alias                         = $Alias
        UserPrincipalName             = $Upn
        PrimarySmtpAddress            = $Smtp
        RecipientType                 = if ($Type -eq 'MailUser') { 'MailUser' } else { 'UserMailbox' }
        RecipientTypeDetails          = $Type
        ExchangeGuid                  = [guid]$ExchangeGuid
        ArchiveGuid                   = [guid]$ArchiveGuid
        ArchiveState                  = $ArchiveState
        ArchiveStatus                 = if ($ArchiveState -eq 'Local') { 'Active' } else { 'None' }
        LegacyExchangeDN              = $LegacyDn
        EmailAddresses                = $addrs
        ExternalEmailAddress          = $ExternalAddress
        LitigationHoldEnabled         = $Litigation
        InPlaceHolds                  = $InPlaceHolds
        ComplianceTagHoldApplied      = $false
        DelayHoldApplied              = $false
        DelayReleaseHoldApplied       = $false
        RetentionPolicy               = 'Default MRM Policy'
        ProhibitSendQuota             = '99 GB (106,300,440,576 bytes)'
        IsDirSynced                   = $DirSynced
        HiddenFromAddressListsEnabled = $false
        EmailAddressPolicyEnabled     = $PolicyEnabled
        WhenCreatedUTC                = $Created.ToUniversalTime()
        WhenChangedUTC                = $script:Now.ToUniversalTime()
        WhenMailboxCreated            = $Created
        SkuAssigned                   = $true
        Guid                          = [guid]$ExchangeGuid
        # statistics
        _ItemCount                    = $ItemCount
        _Bytes                        = $Bytes
        _FolderCount                  = $FolderCount
    }
}

# ---------------------------------------------------------------------------
# FIXTURES - source tenant
# ---------------------------------------------------------------------------
$script:SrcMailboxes = @(
    # Normal live mailbox with an archive. The happy path.
    New-MockMailbox -Tenant Src -Display 'Alice Brennan' -Alias 'alice' `
        -Upn 'alice@source.example.com' -Smtp 'alice@source.example.com' `
        -ExchangeGuid '11111111-1111-1111-1111-111111111111' `
        -ArchiveGuid 'a1111111-1111-1111-1111-111111111111' -ArchiveState 'Local' `
        -ExtraAddresses @('smtp:alice@sourcetenant.mail.onmicrosoft.com','smtp:a.brennan@source.example.com') `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=alice' `
        -ItemCount 48213 -Bytes 32GB

    # UPN does not match primary SMTP. Legal, common, and the classic cutover trap.
    New-MockMailbox -Tenant Src -Display 'Bob Smith' -Alias 'bob.smith' `
        -Upn 'bob.smith@source.example.com' -Smtp 'bob@source.example.com' `
        -ExchangeGuid '22222222-2222-2222-2222-222222222222' `
        -ExtraAddresses @('smtp:bob.smith@sourcetenant.mail.onmicrosoft.com') `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=bobsmith' `
        -ItemCount 22940 -Bytes 14GB

    # Shared mailbox: no interactive sign-in ever, but delegates use it daily.
    New-MockMailbox -Tenant Src -Display 'Sales Enquiries' -Alias 'shared-sales' `
        -Upn 'shared-sales@source.example.com' -Smtp 'sales@source.example.com' -Type 'SharedMailbox' `
        -ExchangeGuid '33333333-3333-3333-3333-333333333333' `
        -ExtraAddresses @('smtp:shared-sales@sourcetenant.mail.onmicrosoft.com') `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=sales' `
        -ItemCount 91044 -Bytes 41GB

    # NO routing address -> the hybrid gate must catch this (F13).
    New-MockMailbox -Tenant Src -Display 'Carol Davies' -Alias 'carol' `
        -Upn 'carol@source.example.com' -Smtp 'carol@source.example.com' `
        -ExchangeGuid '44444444-4444-4444-4444-444444444444' `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=carol' `
        -ItemCount 8801 -Bytes 6GB -PolicyEnabled $false

    # Litigation hold -> preserve fork (F23).
    New-MockMailbox -Tenant Src -Display 'Dave Okafor' -Alias 'dave' `
        -Upn 'dave@source.example.com' -Smtp 'dave@source.example.com' `
        -ExchangeGuid '55555555-5555-5555-5555-555555555555' `
        -ExtraAddresses @('smtp:dave@sourcetenant.mail.onmicrosoft.com') `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=dave' `
        -ItemCount 63001 -Bytes 27GB -Litigation $true -InPlaceHolds @('mbx1a2b3c4d')

    # No LegacyExchangeDN -> X500 warning (F8).
    # ALSO carries a second uppercase SMTP: -> multi-primary, an invalid object
    # that Set-Mailbox refuses to edit (F46).
    New-MockMailbox -Tenant Src -Display 'Eve Lindqvist' -Alias 'eve' `
        -Upn 'eve@source.example.com' -Smtp 'eve@source.example.com' `
        -ExchangeGuid '66666666-6666-6666-6666-666666666666' `
        -ExtraAddresses @('smtp:eve@sourcetenant.mail.onmicrosoft.com','SMTP:e.lindqvist@source.example.com') `
        -ItemCount 1204 -Bytes 2GB

    # >100 GB -> sizing warning; schedules never allow for these.
    New-MockMailbox -Tenant Src -Display 'Frank Whitfield' -Alias 'frank' `
        -Upn 'frank@source.example.com' -Smtp 'frank@source.example.com' `
        -ExchangeGuid '77777777-7777-7777-7777-777777777777' `
        -ArchiveGuid 'a7777777-7777-7777-7777-777777777777' -ArchiveState 'Local' `
        -ExtraAddresses @('smtp:frank@sourcetenant.mail.onmicrosoft.com') `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=frank' `
        -ItemCount 402887 -Bytes 137GB -FolderCount 240

    # Empty ExchangeGuid -> cannot be staged cross-tenant (F7).
    New-MockMailbox -Tenant Src -Display 'Broken Object' -Alias 'broken' `
        -Upn 'broken@source.example.com' -Smtp 'broken@source.example.com' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:broken@sourcetenant.mail.onmicrosoft.com') `
        -ItemCount 3 -Bytes 1MB -FolderCount 4
)

$script:SrcMailUsers = @(
    New-MockMailbox -Tenant Src -Display 'Contractor Gina' -Alias 'gina' `
        -Upn 'gina@source.example.com' -Smtp 'gina@source.example.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExternalAddress 'gina@contractor.example' -ItemCount 0 -Bytes 0
)

# ---------------------------------------------------------------------------
# FIXTURES - target tenant
# ---------------------------------------------------------------------------
$script:TgtMailboxes = @(
    # THE ACCIDENTAL MAILBOX. Correct name, correct address, near-zero content,
    # created during the migration window, different ExchangeGuid. (F3 / F6)
    New-MockMailbox -Tenant Tgt -Display 'Bob Smith' -Alias 'bob.smith' `
        -Upn 'bob.smith@target.example.com' -Smtp 'bob@target.example.com' `
        -ExchangeGuid 'dead0000-0000-0000-0000-00000000beef' `
        -LegacyDn '/o=Target/ou=Exchange Administrative Group/cn=Recipients/cn=bobsmith2' `
        -ItemCount 4 -Bytes 2MB -Created $script:Now.AddDays(-3) -FolderCount 5
)

$script:TgtMailUsers = @(
    # Correctly staged: MailUser, GUID matches the source, X500 stamped.
    New-MockMailbox -Tenant Tgt -Display 'Alice Brennan' -Alias 'alice' `
        -Upn 'alice@target.example.com' -Smtp 'alice@target.example.com' -Type 'MailUser' `
        -ExchangeGuid '11111111-1111-1111-1111-111111111111' `
        -ArchiveGuid 'a1111111-1111-1111-1111-111111111111' `
        -ExternalAddress 'alice@sourcetenant.mail.onmicrosoft.com' `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=alice' `
        -Created $script:Now.AddDays(-5)

    # --- F40: two MEUs holding each other's ExchangeGuid. ------------------
    # Dave's MEU carries EVE's GUID and vice versa. Nothing about this looks
    # wrong to batch validation; it would complete and deliver each mailbox
    # into the other person's account. This is the pair the audit must catch.
    New-MockMailbox -Tenant Tgt -Display 'Dave Okafor' -Alias 'dave' `
        -Upn 'dave@target.example.com' -Smtp 'dave@target.example.com' -Type 'MailUser' `
        -ExchangeGuid '66666666-6666-6666-6666-666666666666' `
        -ExternalAddress 'dave@sourcetenant.mail.onmicrosoft.com' `
        -LegacyDn '/o=Source/ou=Exchange Administrative Group/cn=Recipients/cn=dave' `
        -Created $script:Now.AddDays(-5)

    New-MockMailbox -Tenant Tgt -Display 'Eve Lindqvist' -Alias 'eve' `
        -Upn 'eve@target.example.com' -Smtp 'eve@target.example.com' -Type 'MailUser' `
        -ExchangeGuid '55555555-5555-5555-5555-555555555555' `
        -ExternalAddress 'eve@sourcetenant.mail.onmicrosoft.com' `
        -Created $script:Now.AddDays(-5)
)

# ---------------------------------------------------------------------------
# FIXTURES - hybrid cloud tenant, BEFORE any mailbox has moved
# ---------------------------------------------------------------------------
# The shape neither cross-tenant fixture had, and the one that defeated D3 on
# its first live run. In a hybrid tenant pre-migration the cloud holds almost
# no mailboxes: the mailboxes are on-prem, and the cloud holds MailUser objects
# mirroring them with the synced proxy addresses. A check filtered to
# Kind -eq 'Mailbox' here examines two objects out of ten, one of which is
# Exchange's own Discovery mailbox, and reports a pass.
$script:HybMailboxes = @(
    # A user provisioned cloud-side in a hybrid org - licensed before an
    # on-prem mailbox existed. Real, and the only true mailbox in the tenant.
    New-MockMailbox -Tenant Hyb -Display 'Priya Raman' -Alias 'priya' `
        -Upn 'priya@contoso.com' -Smtp 'priya@contoso.com' `
        -ExchangeGuid 'c0000001-0000-0000-0000-000000000001' `
        -ExtraAddresses @('smtp:priya@contoso.mail.onmicrosoft.com') `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=priya' `
        -DirSynced $true -ItemCount 137 -Bytes 2MB -FolderCount 37

    # Exchange's own plumbing. It has no routing address and never will. Left
    # in the counts it is the loudest thing in the output - on a live run this
    # was the ONLY object the routing gate reported.
    New-MockMailbox -Tenant Hyb -Display 'Discovery Search Mailbox' -Alias 'DiscoverySearchMailbox' `
        -Upn 'DiscoverySearchMailbox@contoso.onmicrosoft.com' `
        -Smtp 'DiscoverySearchMailbox@contoso.onmicrosoft.com' -Type 'DiscoveryMailbox' `
        -ExchangeGuid 'c0000001-0000-0000-0000-0000000000d1' `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=discovery' `
        -ItemCount 5 -Bytes 70KB -FolderCount 23
)

$script:HybMailUsers = @(
    # Eight on-prem mailboxes as the cloud sees them. Six are correctly
    # stamped; two are missing the routing proxy and cannot complete a move.
    New-MockMailbox -Tenant Hyb -Display 'Adam Fletcher' -Alias 'adam' `
        -Upn 'adam@contoso.com' -Smtp 'adam@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:adam@contoso.mail.onmicrosoft.com') `
        -ExternalAddress 'adam@contoso.com' -DirSynced $true `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=adam'

    New-MockMailbox -Tenant Hyb -Display 'Beth Oyelaran' -Alias 'beth' `
        -Upn 'beth@contoso.com' -Smtp 'beth@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:beth@contoso.mail.onmicrosoft.com') `
        -ExternalAddress 'beth@contoso.com' -DirSynced $true `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=beth'

    New-MockMailbox -Tenant Hyb -Display 'Chen Wei' -Alias 'chen' `
        -Upn 'chen@contoso.com' -Smtp 'chen@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:chen@contoso.mail.onmicrosoft.com') `
        -ExternalAddress 'chen@contoso.com' -DirSynced $true `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=chen'

    New-MockMailbox -Tenant Hyb -Display 'Dolores Haig' -Alias 'dolores' `
        -Upn 'dolores@contoso.com' -Smtp 'dolores@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:dolores@contoso.mail.onmicrosoft.com') `
        -ExternalAddress 'dolores@contoso.com' -DirSynced $true `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=dolores'

    New-MockMailbox -Tenant Hyb -Display 'Emeka Nwosu' -Alias 'emeka' `
        -Upn 'emeka@contoso.com' -Smtp 'emeka@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:emeka@contoso.mail.onmicrosoft.com') `
        -ExternalAddress 'emeka@contoso.com' -DirSynced $true `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=emeka'

    # UPN differs from primary SMTP - a name change applied to one and not the
    # other. Invisible to a check that only looks at mailboxes.
    New-MockMailbox -Tenant Hyb -Display 'Fiona Castellanos' -Alias 'fiona' `
        -Upn 'fiona.castellanos@contoso.com' -Smtp 'fiona@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExtraAddresses @('smtp:fiona@contoso.mail.onmicrosoft.com') `
        -ExternalAddress 'fiona@contoso.com' -DirSynced $true `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=fiona'

    # --- F13: the two that cannot complete a move. -------------------------
    # The email address policy never stamped the routing domain on these. They
    # will move and then fail to complete, or complete and stop receiving mail.
    New-MockMailbox -Tenant Hyb -Display 'Grace Abiodun' -Alias 'grace' `
        -Upn 'grace@contoso.com' -Smtp 'grace@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExternalAddress 'grace@contoso.com' -DirSynced $true -PolicyEnabled $false `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=grace'

    New-MockMailbox -Tenant Hyb -Display 'Hugo Lindgren' -Alias 'hugo' `
        -Upn 'hugo@contoso.com' -Smtp 'hugo@contoso.com' -Type 'MailUser' `
        -ExchangeGuid '00000000-0000-0000-0000-000000000000' `
        -ExternalAddress 'hugo@contoso.com' -DirSynced $true -PolicyEnabled $false `
        -LegacyDn '/o=Contoso/ou=Exchange Administrative Group/cn=Recipients/cn=hugo'
)

# ---------------------------------------------------------------------------
# EXO cmdlet stubs, generated per prefix
# ---------------------------------------------------------------------------
function Get-MockSet {
    param([string] $Tenant, [string] $Kind)
    switch ("$Tenant/$Kind") {
        'Src/Mailbox'  { $script:SrcMailboxes }
        'Src/MailUser' { $script:SrcMailUsers }
        'Tgt/Mailbox'  { $script:TgtMailboxes }
        'Tgt/MailUser' { $script:TgtMailUsers }
        'Hyb/Mailbox'  { $script:HybMailboxes }
        'Hyb/MailUser' { $script:HybMailUsers }
    }
}

$script:MockOrgNames = @{
    Src = 'sourcetenant.onmicrosoft.com'
    Tgt = 'targettenant.onmicrosoft.com'
    Hyb = 'contoso.onmicrosoft.com'
}

foreach ($p in @('Src','Tgt','Hyb')) {
    $tenant = $p

    Set-Item -Path "function:script:Get-${p}OrganizationConfig" -Value ([scriptblock]::Create(@"
[CmdletBinding()] param()
[pscustomobject]@{ Name = '$($script:MockOrgNames[$p])'; Identity = '$p-Org' }
"@))

    Set-Item -Path "function:script:Get-${p}Mailbox" -Value {
        [CmdletBinding()]
        param([Parameter(ValueFromPipeline)][string] $Identity, $ResultSize, [switch] $Archive,
              [switch] $SoftDeletedMailbox, [switch] $InactiveMailboxOnly)
        $set = Get-MockSet -Tenant $tenant -Kind 'Mailbox'
        if ($Identity) { $set | Where-Object { $_.PrimarySmtpAddress -eq $Identity -or $_.UserPrincipalName -eq $Identity -or $_.Identity -eq $Identity } }
        else { $set }
    }.GetNewClosure()

    Set-Item -Path "function:script:Get-${p}MailUser" -Value {
        [CmdletBinding()]
        param([Parameter(ValueFromPipeline)][string] $Identity, $ResultSize)
        $set = Get-MockSet -Tenant $tenant -Kind 'MailUser'
        if ($Identity) { $set | Where-Object { $_.PrimarySmtpAddress -eq $Identity -or $_.UserPrincipalName -eq $Identity } }
        else { $set }
    }.GetNewClosure()

    Set-Item -Path "function:script:Get-${p}Recipient" -Value {
        [CmdletBinding()]
        param([Parameter(ValueFromPipeline)][string] $Identity, $ResultSize)
        $set = @(Get-MockSet -Tenant $tenant -Kind 'Mailbox') + @(Get-MockSet -Tenant $tenant -Kind 'MailUser')
        if ($Identity) { $set | Where-Object { $_.PrimarySmtpAddress -eq $Identity -or $_.UserPrincipalName -eq $Identity } }
        else { $set }
    }.GetNewClosure()

    Set-Item -Path "function:script:Get-${p}MailboxStatistics" -Value {
        [CmdletBinding()]
        param([Parameter(ValueFromPipeline)][string] $Identity, [switch] $Archive)
        $m = @(Get-MockSet -Tenant $tenant -Kind 'Mailbox') |
             Where-Object { $_.PrimarySmtpAddress -eq $Identity -or $_.UserPrincipalName -eq $Identity -or $_.Identity -eq $Identity }
        if (-not $m) { return }
        [pscustomobject]@{
            DisplayName          = $m.DisplayName
            ItemCount            = $m._ItemCount
            DeletedItemCount     = [int]($m._ItemCount * 0.03)
            TotalItemSize        = New-SizeString -Bytes $m._Bytes
            TotalDeletedItemSize = New-SizeString -Bytes ([int64]($m._Bytes * 0.05))
            LastLogonTime        = (Get-Date).AddHours(-2)   # deliberately misleading - weak signal
            MailboxGuid          = $m.ExchangeGuid
        }
    }.GetNewClosure()

    Set-Item -Path "function:script:Get-${p}MailboxFolderStatistics" -Value {
        [CmdletBinding()]
        param([Parameter(ValueFromPipeline)][string] $Identity, $FolderScope)
        $m = @(Get-MockSet -Tenant $tenant -Kind 'Mailbox') |
             Where-Object { $_.PrimarySmtpAddress -eq $Identity -or $_.UserPrincipalName -eq $Identity -or $_.Identity -eq $Identity }
        if (-not $m) { return }
        # Spread the item count over the folder count; remainder into the Inbox.
        $n = [math]::Max($m._FolderCount, 1)
        $per = [int][math]::Floor($m._ItemCount / $n)
        1..$n | ForEach-Object {
            $name = switch ($_) { 1 {'Inbox'} 2 {'Sent Items'} 3 {'Deleted Items'} 4 {'Calendar'} default {"Folder$_"} }
            $items = if ($_ -eq 1) { $per + ($m._ItemCount - ($per * $n)) } else { $per }
            [pscustomobject]@{
                Name          = $name
                FolderPath    = "/$name"
                ItemsInFolder = $items
                FolderSize    = New-SizeString -Bytes ([int64]($m._Bytes / $n))
            }
        }
    }.GetNewClosure()
}

# ---------------------------------------------------------------------------
# Microsoft Graph stubs
# ---------------------------------------------------------------------------
$script:GraphUsers = @(
    @{ Name='Alice Brennan';   Upn='alice@source.example.com';        Sync=$true;  Sam='alice';   OnPremUpn='alice@source.example.com';
       Inter=-1;   NonInter=-1;   Skus=@('c7df2760-2c81-4ef7-b578-5b5392b571df'); ByGroup=$null }

    # Cloud UPN differs from on-prem UPN -> divergence (F21).
    @{ Name='Bob Smith';       Upn='bob.smith@source.example.com';    Sync=$true;  Sam='bsmith';  OnPremUpn='bob@source.local';
       Inter=-2;   NonInter=-1;   Skus=@('c7df2760-2c81-4ef7-b578-5b5392b571df'); ByGroup=$null }

    # NO interactive sign-in, recent non-interactive -> must NOT be called stale (F31).
    @{ Name='Sales Enquiries'; Upn='shared-sales@source.example.com'; Sync=$false; Sam=$null;     OnPremUpn=$null;
       Inter=$null; NonInter=-1;  Skus=@();                                          ByGroup=$null }

    # Licence assigned BY GROUP -> user-level removal will silently fail (F22).
    @{ Name='Carol Davies';    Upn='carol@source.example.com';        Sync=$true;  Sam='carol';   OnPremUpn='carol@source.example.com';
       Inter=-4;   NonInter=-4;   Skus=@('6fd2c87f-b296-42f0-b197-1e91e994b900');
       ByGroup='bbbbbbbb-2222-3333-4444-555555555555' }

    # No sign-in data at all -> UNKNOWN, not stale (F32).
    @{ Name='Eve Lindqvist';   Upn='eve@source.example.com';          Sync=$false; Sam=$null;     OnPremUpn=$null;
       Inter=$null; NonInter=$null; Skus=@('c7df2760-2c81-4ef7-b578-5b5392b571df'); ByGroup=$null }

    # Genuinely dormant.
    @{ Name='Frank Whitfield'; Upn='frank@source.example.com';        Sync=$false; Sam=$null;     OnPremUpn=$null;
       Inter=-420; NonInter=-400; Skus=@('c7df2760-2c81-4ef7-b578-5b5392b571df'); ByGroup=$null }
)

function ConvertTo-MockGraphUser {
    param($U)

    $sia = $null
    if (-not $script:MockConfig.SuppressSignIn) {
        $inter    = if ($null -ne $U.Inter)    { $script:Now.AddDays($U.Inter) }    else { $null }
        $nonInter = if ($null -ne $U.NonInter) { $script:Now.AddDays($U.NonInter) } else { $null }
        if ($inter -or $nonInter) {
            $sia = [pscustomobject]@{
                LastSignInDateTime               = $inter
                LastNonInteractiveSignInDateTime = $nonInter
            }
        }
    }

    [pscustomobject]@{
        Id                          = [guid]::NewGuid().ToString()
        DisplayName                 = $U.Name
        UserPrincipalName           = $U.Upn
        Mail                        = $U.Upn
        AccountEnabled              = $true
        UserType                    = 'Member'
        CreatedDateTime             = $script:Now.AddYears(-2)
        SignInActivity              = $sia
        OnPremisesSyncEnabled       = $U.Sync
        OnPremisesUserPrincipalName = $U.OnPremUpn
        OnPremisesSamAccountName    = $U.Sam
        OnPremisesDistinguishedName = if ($U.Sam) { "CN=$($U.Name),OU=Users,DC=source,DC=local" } else { $null }
        OnPremisesImmutableId       = if ($U.Sync) { [Convert]::ToBase64String([guid]::NewGuid().ToByteArray()) } else { $null }
        OnPremisesLastSyncDateTime  = if ($U.Sync) { $script:Now.AddMinutes(-20) } else { $null }
        AssignedLicenses            = @($U.Skus | ForEach-Object { [pscustomobject]@{ SkuId = $_ } })
        LicenseAssignmentStates     = @($U.Skus | ForEach-Object {
                                        [pscustomobject]@{ SkuId = $_; AssignedByGroup = $U.ByGroup; State = 'Active'; Error = 'None' } })
        ProxyAddresses              = @("SMTP:$($U.Upn)")
    }
}

function Get-MgContext {
    [CmdletBinding()] param()
    [pscustomobject]@{
        TenantId = $script:MockConfig.GraphTenantId
        Account  = $script:MockConfig.GraphAccount
        Scopes   = $script:MockConfig.GraphScopes
    }
}

function Get-MgUser {
    [CmdletBinding()]
    param([string] $UserId, [switch] $All, $Property, $Filter)
    $set = $script:GraphUsers | ForEach-Object { ConvertTo-MockGraphUser -U $_ }
    if ($UserId) { $set | Where-Object { $_.UserPrincipalName -eq $UserId } } else { $set }
}

function Get-MgOrganization {
    [CmdletBinding()] param($Property)
    [pscustomobject]@{
        DisplayName                = 'Source Tenant Ltd'
        OnPremisesSyncEnabled      = $script:MockConfig.SyncEnabled
        OnPremisesLastSyncDateTime = $script:Now.AddHours(-1 * $script:MockConfig.LastSyncHoursAgo)
        VerifiedDomains            = @(
            [pscustomobject]@{ Name='source.example.com';                        Type='Managed'; IsDefault=$true;  IsInitial=$false }
            [pscustomobject]@{ Name='sourcetenant.onmicrosoft.com';      Type='Managed'; IsDefault=$false; IsInitial=$true  }
            [pscustomobject]@{ Name='sourcetenant.mail.onmicrosoft.com'; Type='Managed'; IsDefault=$false; IsInitial=$false }
        )
    }
}

function Get-MgSubscribedSku {
    [CmdletBinding()] param()
    @(
        [pscustomobject]@{ SkuPartNumber='SPE_E3';                    SkuId='05e9a617-0261-4cee-bb44-138d3ef5d965'; PrepaidUnits=[pscustomobject]@{Enabled=250}; ConsumedUnits=241 }
        [pscustomobject]@{ SkuPartNumber='EXCHANGESTANDARD';          SkuId='4b9405b0-7788-4568-add1-99614e613b69'; PrepaidUnits=[pscustomobject]@{Enabled=50};  ConsumedUnits=12  }
        [pscustomobject]@{ SkuPartNumber='CROSSTENANT_USER_DATA_MIGRATION'; SkuId='b1d0b1d0-0000-0000-0000-000000000001'; PrepaidUnits=[pscustomobject]@{Enabled=10}; ConsumedUnits=0 }
    )
}

function Get-MgGroup {
    [CmdletBinding()] param([string] $GroupId)
    [pscustomobject]@{
        DisplayName    = 'LIC-M365-E3-Standard'
        Id             = $GroupId
        GroupTypes     = @('DynamicMembership')
        MembershipRule = '(user.department -eq "Sales")'
    }
}

Export-ModuleMember -Function @(
    'Get-Src*','Get-Tgt*','Get-Hyb*','Get-Mg*','Get-MockSet',
    'Set-MockScenario','Reset-MockScenario','New-SizeString'
)
