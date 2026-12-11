param([Parameter(Mandatory=$true)][string]$Launcher)
$ErrorActionPreference = 'Stop'
$folder = Split-Path $Launcher -Parent
$beforeFile = (Get-Acl -LiteralPath $Launcher).Sddl
$beforeFolder = (Get-Acl -LiteralPath $folder).Sddl
& $Launcher $Launcher --self-test
if ($LASTEXITCODE -ne 0) { throw 'AppContainer network isolation failed' }
if ((Get-Acl -LiteralPath $Launcher).Sddl -ne $beforeFile -or
    (Get-Acl -LiteralPath $folder).Sddl -ne $beforeFolder) { throw 'Scoped ACL was not restored' }
# Fresh runner directories can have legacy DACLs without AUTO_INHERITED.
# Exercise both protected and inherited child ACLs in an owned fixture.
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class OfflineAclFixture {
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool ConvertStringSecurityDescriptorToSecurityDescriptorW(string sddl, uint revision, out IntPtr descriptor, out uint size);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SetFileSecurityW(string path, uint information, IntPtr descriptor);
    [DllImport("kernel32.dll")]
    static extern IntPtr LocalFree(IntPtr memory);
    public static void Set(string path, string sddl) {
        IntPtr descriptor; uint size;
        if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, out descriptor, out size))
            throw new System.ComponentModel.Win32Exception();
        try {
            if (!SetFileSecurityW(path, 4, descriptor)) throw new System.ComponentModel.Win32Exception();
        } finally { LocalFree(descriptor); }
    }
}
'@
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('ow1-acl-test-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $fixtureExe = Join-Path $fixture 'ow1-offline-launch.exe'
    Copy-Item -LiteralPath $Launcher -Destination $fixtureExe
    $ownerSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    foreach ($protectedChild in @($true, $false)) {
        [OfflineAclFixture]::Set($fixture, "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;$ownerSid)")
        $childSddl = if ($protectedChild) { "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;$ownerSid)" }
            else { "D:(A;ID;FA;;;SY)(A;ID;FA;;;BA)(A;ID;FA;;;$ownerSid)" }
        [OfflineAclFixture]::Set($fixtureExe, $childSddl)
        $fixtureBeforeFolder = (Get-Acl -LiteralPath $fixture).Sddl
        $fixtureBeforeFile = (Get-Acl -LiteralPath $fixtureExe).Sddl
        & $fixtureExe $fixtureExe --self-test
        if ($LASTEXITCODE -ne 0) { throw 'Legacy ACL isolation fixture failed' }
        if ((Get-Acl -LiteralPath $fixtureExe).Sddl -ne $fixtureBeforeFile -or
            (Get-Acl -LiteralPath $fixture).Sddl -ne $fixtureBeforeFolder) {
            throw "Legacy ACL was not restored (protected child: $protectedChild)"
        }
    }
} finally {
    # The only recursive cleanup is the exact newly created temporary fixture.
    $resolvedFixture = [IO.Path]::GetFullPath($fixture)
    $tempPrefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (!$resolvedFixture.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        (Split-Path $resolvedFixture -Leaf) -notlike 'ow1-acl-test-*') { throw 'Unsafe ACL fixture cleanup path' }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
foreach ($mode in @('--wmi-workaround', '--run-offline', '--map-probe', '--map-probe-no-speech', '--map-probe-preload',
    '--map-probe-voice-request', '--map-probe-stages', '--catalogue-schema-probe', '--catalogue-import-probe',
    '--retail-snapshot', '--retail-offline', '--retail-private', '--retail-map-probe', '--retail-map-worker-probe', '--retail-map-tick-probe',
    '--retail-map-context-probe', '--retail-map-context-tick-probe', '--retail-map-context-tick-debug', '--retail-map-loader-probe', '--retail-map-resource-probe', '--retail-map-loading-context-probe', '--retail-map-metadata-probe')) {
    $rejection = & $Launcher $Launcher $mode 2>&1
    if ($LASTEXITCODE -eq 0) { throw 'Unknown executable accepted for in-memory patch' }
    $expected = if ($mode.StartsWith('--retail-')) { 'Retail launch only supports the fingerprinted final OW1 executable' }
        else { 'WMI workaround only supports verified Overwatch 1.0.1.27578' }
    if (($rejection | Out-String) -notlike "*$expected*") {
        throw "Mode $mode did not reach its executable fingerprint guard: $rejection"
    }
}
foreach ($duration in @('14401','-1','NaN','99999','999999')) {
    $rejection = & $Launcher $Launcher --retail-private --run-for $duration 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Private run duration*') {
        throw "Invalid private run duration accepted: $duration"
    }
}
foreach ($arguments in @(
    @('--server','not-an-ip','--forward','1119:21119','--run-for','1'),
    @('--server','0.0.0.0','--forward','1119:21119','--run-for','1'),
    @('--server','192.0.2.1','--server','192.0.2.2','--forward','1119:21119','--run-for','1'))) {
    $rejection = & $Launcher $Launcher --retail-private @arguments 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Specify --server once, as one IPv4 address*') { throw "Invalid --server accepted: $($arguments -join ' ')" }
}
$rejection = & $Launcher $Launcher --retail-private --server 192.0.2.1 --run-for 1 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*--server needs at least one --forward*') { throw '--server without a forward accepted' }
# 0 is an explicit unlimited session: it passes duration parsing and stops at the executable guard.
$rejection = & $Launcher $Launcher --retail-private --run-for 0 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -like '*Private run duration*') { throw "Explicit unlimited session (--run-for 0) rejected by duration parsing: $rejection" }
foreach ($pair in @(@('0','0'), @('0','5'), @('5','0'))) {
    $rejection = & $Launcher $Launcher --retail-private --run-for $pair[0] --run-for $pair[1] 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*specified once*') { throw "Repeated --run-for accepted: $($pair -join ',')" }
}
foreach ($arguments in @(
    @('--udp-forward','1119:21120'),
    @('--udp-forward','1120:21120','--run-for','1'),
    @('--udp-forward','1119:21120','--udp-forward','1119:21121','--run-for','1'))) {
    $rejection = & $Launcher $Launcher --retail-private @arguments 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*UDP diagnostic requires*') { throw 'Invalid UDP diagnostic accepted' }
}
# The UDP/CA/TLS bound equals the general private bound (four hours): 14401 fails the duration parser first.
$rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --udp-forward 1119:21120 --run-for 14401 -- --BNetServer=127.0.0.1:1119 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Private run duration*') { throw 'UDP lifetime bound exceeded' }
$rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --observe-tls --run-for 14401 -- --BNetServer=127.0.0.1:1119 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Private run duration*') { throw 'TLS lifetime bound exceeded' }
$rejection = & $Launcher $Launcher --retail-private --observe-tls 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*TLS observer requires a 1..14400-second run*') { throw 'Unbounded TLS observation accepted' }
$rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --run-for 1 --observe-tls -- --BNetServer=127.0.0.1:1119 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Retail launch only supports the fingerprinted final OW1 executable*') { throw 'TLS observation did not reject an unrelated executable' }
$rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --run-for 1 --observe-tls -- --BNetServer=example.invalid:1119 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*TLS observer requires a 1..14400-second run*') { throw 'TLS observation accepted a different endpoint' }
foreach ($arguments in @(
    @('--preload-practice-header'),
    @('--preload-practice-header','--forward','1119:21119','--udp-forward','1119:21120','--run-for','1','--','--BNetServer=127.0.0.1:1119'))) {
    $rejection = & $Launcher $Launcher --retail-private @arguments 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Practice preload control requires*') {
        throw 'Private preload accepted without its bounded own-key session'
    }
}
$rejection = & $Launcher $Launcher --retail-private --preload-practice-header --preload-practice-header 2>&1
if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Specify Practice preload control once*') {
    throw 'Duplicate private preload accepted'
}
$certificateFixture = Join-Path ([IO.Path]::GetTempPath()) ('ow1-public-cert-test-' + [guid]::NewGuid() + '.pem')
try {
    # Author-written framing fixture, not an actual certificate. No game call
    # can occur: the unrelated launcher must reach the executable hash guard.
    Set-Content -LiteralPath $certificateFixture -Value "-----BEGIN CERTIFICATE-----`nfixture`n-----END CERTIFICATE-----" -Encoding ascii
    $rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --run-for 1 --trust-ca $certificateFixture -- --BNetServer=127.0.0.1:1119 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Retail launch only supports the fingerprinted final OW1 executable*') {
        throw 'CA probe did not reject an unrelated executable before mutation'
    }
    $rejection = & $Launcher $Launcher --retail-private --trust-ca $certificateFixture 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*CA probe requires a 1..14400-second run*') { throw 'Unbounded CA probe accepted' }
    foreach ($server in @('--BNetServer=example.invalid:1119', '--BNetServer=127.0.0.1:1120')) {
        $rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --run-for 1 --trust-ca $certificateFixture -- $server 2>&1
        if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*exact loopback BNetServer argument*') { throw 'CA probe accepted a different service endpoint' }
    }
    $rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --run-for 14401 --trust-ca $certificateFixture -- --BNetServer=127.0.0.1:1119 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Private run duration*') { throw 'CA lifetime bound exceeded' }
    # The combined boundary case must pass UDP, CA and TLS duration checks, then
    # reject this unrelated executable before any client launch or mutation.
    foreach ($duration in @(180,301,14400)) {
        $rejection = & $Launcher $Launcher --retail-private --forward 1119:21119 --udp-forward 1119:21120 --run-for $duration --trust-ca $certificateFixture --observe-tls -- --BNetServer=127.0.0.1:1119 2>&1
        if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Retail launch only supports the fingerprinted final OW1 executable*') {
            throw "Bounded combined diagnostic did not reach the fingerprint guard: $duration"
        }
    }
    Set-Content -LiteralPath $certificateFixture -Value "-----BEGIN CERTIFICATE-----`nfixture PRIVATE KEY`n-----END CERTIFICATE-----" -Encoding ascii
    $rejection = & $Launcher $Launcher --retail-private --trust-ca $certificateFixture 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*without private keys*') { throw 'Private-key-containing CA input accepted' }
} finally { Remove-Item -LiteralPath $certificateFixture -Force }
$modulusFixture = Join-Path ([IO.Path]::GetTempPath()) ('ow1-public-modulus-test-' + [guid]::NewGuid() + '.modulus')
try {
    [byte[]]$publicBytes = New-Object byte[] 256
    $publicBytes[0] = 1; $publicBytes[255] = 128
    [IO.File]::WriteAllBytes($modulusFixture, $publicBytes)
    $rejection = & $Launcher $Launcher --retail-private --trust-lobby-key $modulusFixture 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*requires bounded loopback*') { throw 'Unscoped lobby key installation accepted' }
    $rejection = & $Launcher $Launcher --retail-private --trust-lobby-key $modulusFixture --trust-lobby-key $modulusFixture 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*Specify own lobby public modulus once*') { throw 'Duplicate lobby modulus accepted' }
    $publicBytes[0] = 0
    [IO.File]::WriteAllBytes($modulusFixture, $publicBytes)
    $rejection = & $Launcher $Launcher --retail-private --trust-lobby-key $modulusFixture 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*must be odd and exactly 2048 bits*') { throw 'Even lobby modulus accepted' }
    [IO.File]::WriteAllBytes($modulusFixture, [byte[]]@(1,2,3))
    $rejection = & $Launcher $Launcher --retail-private --trust-lobby-key $modulusFixture 2>&1
    if ($LASTEXITCODE -eq 0 -or ($rejection | Out-String) -notlike '*exactly 256 little-endian bytes*') { throw 'Wrong-size lobby modulus accepted' }
} finally { Remove-Item -LiteralPath $modulusFixture -Force }
if ((Get-Acl -LiteralPath $Launcher).Sddl -ne $beforeFile -or
    (Get-Acl -LiteralPath $folder).Sddl -ne $beforeFolder) { throw 'Rejected patch changed ACL' }
Write-Host 'Isolation, ACL restoration and unknown-build rejection passed.'
