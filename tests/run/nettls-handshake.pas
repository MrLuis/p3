(* nettls: ASN.1 DER / PEM / X.509v3 parsing, RFC 5280 chain validation
   (Root -> Intermediate -> Leaf, PathLen, BasicConstraints, expiration),
   RFC 6125 SAN DNS wildcard and IPv4 matching, TLS 1.3 (RFC 8446) handshakes
   across all three cipher suites ($1301, $1302, $1303), X25519 and P-256
   ECDHE, HelloRetryRequest with message_hash transcript replacement,
   Ed25519 / ECDSA P-256 / 2048-bit RSA-PSS authentication, ALPN negotiation
   and mismatch rejection, post-handshake KeyUpdate, multi-record (>40 KB)
   and 1-byte drip streaming, ciphertext tamper and truncation rejection,
   and live loopback sockets on both netasync (TlsConnect/TlsAccept) and
   netloop (TlsEnableLoop).
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nettls-handshake.expected
*)
{$H+}
program nettls_handshake;
uses sysutils, threading, hashes, crypto, netasync, netloop, nettls;

const
  RsaCertPem =
    '-----BEGIN CERTIFICATE-----'#10 +
    'MIIC3jCCAcagAwIBAgIEB1vNFTANBgkqhkiG9w0BAQsFADAZMRcwFQYDVQQDDA5y'#10 +
    'c2EudGVzdC5sb2NhbDAeFw0yMDAxMDEwMDAwMDBaFw00NTAxMDEwMDAwMDBaMBkx'#10 +
    'FzAVBgNVBAMMDnJzYS50ZXN0LmxvY2FsMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A'#10 +
    'MIIBCgKCAQEAvFWft5hXNI6yibV2GJaI0lvQ/7rJBfgs0BwxFvcNTtgXTg/mYItz'#10 +
    'OaXNzbDdkXhRQZQOdbfSxnxXLCv2r43pSjD4TymAjIA9A4MKEgF07PHoVp477DHj'#10 +
    '5VWQQ8g9NTh9hYhZlbyVaykjjyPX3T9Sxv5rolKtHnePggJf+fs0k7ItS4xTnwc8'#10 +
    'Xd4wewR6if0srjmDh1D9uFTZ5ufGm3Sj9ugpP1rooLgkA4+HB5dwfQdKbi8XVCzM'#10 +
    'O0ZrAHE8ouuhHCcC+VZMsB3QB96KcnLRC/j4klzWza+djrqzmaVT/RpSX3J4ERQE'#10 +
    'gSZubbX6Jc0DKcNqiaL8qFiFhooGZ1cloQIDAQABoy4wLDAPBgNVHRMBAf8EBTAD'#10 +
    'AQH/MBkGA1UdEQQSMBCCDnJzYS50ZXN0LmxvY2FsMA0GCSqGSIb3DQEBCwUAA4IB'#10 +
    'AQBvh06L20G11jytpxpWV89VXEKoYH+vjFm0Lnz1vklNbbd8Hwq3cUePPBVO+Kcz'#10 +
    'z+RHLz8XanbQB31akdg3vFN6AHQ4Zf/tJ9I9eA7Pg8w2s3+Z9ZRFIi8/8idLL6wd'#10 +
    'h6L0ladDdY0uWOQq//7KsMdA8G8Z/flR3EfNYeBRwwMOdVcwgVZ/axZCo51lR59X'#10 +
    'egwGdufUIo+pwklntVmXoDrS+7XOsJTYyGVwmyjzsqqihHR6txE4f82PNzxzzLs2'#10 +
    '13JX3WfX7VmSlkCvVG92ePIujg/9E+bk5qlD8y1YnnoY0U5eUMVMfN+QLc2qYoTm'#10 +
    'WIQmD6P4OEzyEmdsy6CdU4PV'#10 +
    '-----END CERTIFICATE-----'#10;

  RsaKeyPem =
    '-----BEGIN PRIVATE KEY-----'#10 +
    'MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQC8VZ+3mFc0jrKJ'#10 +
    'tXYYlojSW9D/uskF+CzQHDEW9w1O2BdOD+Zgi3M5pc3NsN2ReFFBlA51t9LGfFcs'#10 +
    'K/avjelKMPhPKYCMgD0DgwoSAXTs8ehWnjvsMePlVZBDyD01OH2FiFmVvJVrKSOP'#10 +
    'I9fdP1LG/muiUq0ed4+CAl/5+zSTsi1LjFOfBzxd3jB7BHqJ/SyuOYOHUP24VNnm'#10 +
    '58abdKP26Ck/WuiguCQDj4cHl3B9B0puLxdULMw7RmsAcTyi66EcJwL5VkywHdAH'#10 +
    '3opyctEL+PiSXNbNr52OurOZpVP9GlJfcngRFASBJm5ttfolzQMpw2qJovyoWIWG'#10 +
    'igZnVyWhAgMBAAECggEADpVndEKOLNTd8LmbUaUafDDoRV0z4svzFbxmdWZKYrAW'#10 +
    'Aeag9W88TBr8OEYj/3c8fOJXn6L35dnMBZtz6JKJyEPJfpZyogPuID79684EErMF'#10 +
    'cED5gpKMbf5LA7dWPLBJUVVGcUi0nfiGDI1UfQlBwi9Xq1lRQYTgQ8t7nh0R1waO'#10 +
    'DikwdyLYn4uTXJ0QtbZKj120LhTJKMQySQ8AWeSiFMe4hoQysISa6W4VDSdiTuJA'#10 +
    'jgBOKgkQRLHybLHBDAmsK94v/6t5UnwO2UmML9f1YLV2MOb46JzHhAFz+o+Ffnqh'#10 +
    '1we0Ss9eJybwx7EffKn3+7hRpHaQKzu9YCjZdCTN1wKBgQDzgrDvFDx6oDMvwcuA'#10 +
    'rIgSw7H+T1vXrIIlFsqTDgM/9ZsBXbAOLVIG9OUkIaAtVoBaxPLqZEV2aVLkqqY6'#10 +
    'VNG/xD4xq7wXDyZ2DNnZt1BbS5uYgeydLkncFawkLsRMND6MqAPNkWlrl93riNQO'#10 +
    'ma+5ATIpMBq4kOD06J8eNIOg/wKBgQDF/ne7dZS74uc2sK0CKoVBUGxjFilDU65M'#10 +
    'mPaU9W+kp5ybqoLmHi6x3kfcGOsoTNy84kDd8sJV1zhmv9pfyCIgOJcYUfEpByyA'#10 +
    '8t5HHPCtKCWJpWtiLRivpsL6QmN0BdLExEbXGYpy6rDk040WenX9Y3JbMm1SWkcU'#10 +
    '7kguurqZXwKBgC88lef6y/SZqPRFqp1OWqMRNTD44f8HZsOdFTTLjhPVJ/lu3B0T'#10 +
    '64qP7PdCUpkY45M4C0suok7jBYJ4HADKvVluzwXBo53xgWt6+LOEHOFo3EkMQwMG'#10 +
    'nKtFxPvL2qZRqCSO3xX8dC+76P+srj4az/yaX8mfnD9bU1gO2/b3BuWvAoGBAI9U'#10 +
    'hrLDDNfzC7Rws930kCDXKo+UlGxz4KL8vMza3GZTHDEof7g8s0r6AgVYWKwE8Gsg'#10 +
    'UxsZSQvBUMg5LMnX5LR0oxTtBOrRkasLplPOpICFpp79jD43LT7DNzTZ6IsuSAU/'#10 +
    'nZTLnYlRUptkdieGoXG8kyVn3PIX/ostcD272ad7AoGBAKE9/Yr55t+KWbuVS5nC'#10 +
    'KPHyS5CPbbY1QULpUh8mTxTYznx4mFSYMuMRs+1wJYAS6zg2SM0o92saOLpokbuP'#10 +
    'PXoqgVtpdJYeyCgbdr+QLJPt0QxjbmFxj2i6BmRxrqbQ+VXk+/+agPcXkiM4THvT'#10 +
    'fsOx7WSdenCHYnjECMPDPBcy'#10 +
    '-----END PRIVATE KEY-----'#10;

function Pattern(N: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, N);
  for i := 1 to N do
    Result[i] := Chr(((i * 37) + 11) mod 251);
end;

procedure PumpPair(Cli, Srv: TTlsEngine; DripOneByte: Boolean = false);
var
  wire: string;
  i: Integer;
  moved: Boolean;
begin
  repeat
    moved := false;
    if Cli.HasOutbound then
    begin
      wire := Cli.TakeOutbound;
      moved := true;
      if DripOneByte then
        for i := 1 to Length(wire) do
          Srv.FeedCiphertextStr(Copy(wire, i, 1))
      else
        Srv.FeedCiphertextStr(wire);
    end;
    if Srv.HasOutbound then
    begin
      wire := Srv.TakeOutbound;
      moved := true;
      if DripOneByte then
        for i := 1 to Length(wire) do
          Cli.FeedCiphertextStr(Copy(wire, i, 1))
      else
        Cli.FeedCiphertextStr(wire);
    end;
  until not moved or (Cli.Failed and Srv.Failed);
end;

procedure TestX509AndChains;
var
  rootCert, rootKey, intCert, intKey, leafCert, leafKey: string;
  subCaCert, subCaKey, badLeafCert, badLeafKey, expCert, expKey: string;
  nonCaCert, nonCaKey, nonCaLeafCert, nonCaLeafKey: string;
  certs: TX509CertArray;
  store, emptyStore: TTlsRootStore;
  err: string;
  i: Integer;
begin
  { Wildcard & IPv4 SAN matching }
  TlsMakeSelfSignedCert('wild.local', ['*.example.com', 'exact.local'], ['127.0.0.1'],
                        leafCert, leafKey, tkEcP256, 30);
  certs := TX509Cert.ParsePemChain(leafCert);
  Writeln('san wild ok: ',
    certs[0].MatchesHost('api.example.com') and
    certs[0].MatchesHost('API.EXAMPLE.COM.') and
    certs[0].MatchesHost('exact.local') and
    certs[0].MatchesHost('127.0.0.1') and
    not certs[0].MatchesHost('a.b.example.com') and
    not certs[0].MatchesHost('example.com') and
    not certs[0].MatchesHost('127.0.0.2') and
    not certs[0].MatchesHost('wild.local')); { CN ignored when SAN present }
  for i := 0 to High(certs) do certs[i].Free;

  { 3-tier chain: Ed25519 Root -> P-256 Intermediate (PathLen=0) -> Ed25519 Leaf }
  TlsMakeSelfSignedCert('Test Root CA', [], [], rootCert, rootKey, tkEd25519, 3650);
  TlsMakeSignedCert('Test Intermediate CA', [], [], true, 0,
                    rootCert, rootKey, intCert, intKey, tkEcP256);
  TlsMakeSignedCert('app.test.local', ['app.test.local', '*.svc.local'], ['127.0.0.1'],
                    false, -1, intCert, intKey, leafCert, leafKey, tkEd25519);

  store := TTlsRootStore.Create;
  emptyStore := TTlsRootStore.Create;
  try
    store.LoadPem(rootCert);
    certs := TX509Cert.ParsePemChain(leafCert + intCert);
    Writeln('chain 3-tier valid: ',
      store.VerifyChain(certs, 'app.test.local', 0, err) and
      store.VerifyChain(certs, 'db.svc.local', 0, err) and
      store.VerifyChain(certs, '127.0.0.1', 0, err));
    Writeln('chain wrong host rejected: ',
      not store.VerifyChain(certs, 'wrong.test.local', 0, err));
    Writeln('chain untrusted root rejected: ',
      not emptyStore.VerifyChain(certs, 'app.test.local', 0, err));
    for i := 0 to High(certs) do certs[i].Free;

    { Expired leaf rejected }
    TlsMakeSignedCert('app.test.local', ['app.test.local'], [], false, -1,
                      intCert, intKey, expCert, expKey, tkEcP256, -7200, -3600);
    certs := TX509Cert.ParsePemChain(expCert + intCert);
    Writeln('chain expired rejected: ',
      not store.VerifyChain(certs, 'app.test.local', 0, err));
    for i := 0 to High(certs) do certs[i].Free;

    { PathLen=0 violation: Intermediate(PathLen=0) -> SubCA -> Leaf rejected }
    TlsMakeSignedCert('Sub CA', [], [], true, 0,
                      intCert, intKey, subCaCert, subCaKey, tkEcP256);
    TlsMakeSignedCert('app.test.local', ['app.test.local'], [], false, -1,
                      subCaCert, subCaKey, badLeafCert, badLeafKey, tkEcP256);
    certs := TX509Cert.ParsePemChain(badLeafCert + subCaCert + intCert);
    Writeln('chain pathlen violation rejected: ',
      not store.VerifyChain(certs, 'app.test.local', 0, err));
    for i := 0 to High(certs) do certs[i].Free;

    { Non-CA intermediate signing leaf rejected }
    TlsMakeSignedCert('Not A CA', ['notca.local'], [], false, -1,
                      rootCert, rootKey, nonCaCert, nonCaKey, tkEcP256);
    TlsMakeSignedCert('app.test.local', ['app.test.local'], [], false, -1,
                      nonCaCert, nonCaKey, nonCaLeafCert, nonCaLeafKey, tkEcP256);
    certs := TX509Cert.ParsePemChain(nonCaLeafCert + nonCaCert);
    Writeln('chain non-ca signer rejected: ',
      not store.VerifyChain(certs, 'app.test.local', 0, err));
    for i := 0 to High(certs) do certs[i].Free;
  finally
    store.Free;
    emptyStore.Free;
  end;
end;

procedure TestSansIoMatrix;
const
  Suites: array[0..2] of Word = (
    TLS_AES_128_GCM_SHA256,
    TLS_AES_256_GCM_SHA384,
    TLS_CHACHA20_POLY1305_SHA256
  );
var
  rootCert, rootKey, intCert, intKey, leafCert, leafKey: string;
  store: TTlsRootStore;
  srvCfg: TTlsServerConfig;
  cliCfg: TTlsClientConfig;
  cli, srv: TTlsEngine;
  i: Integer;
  bigMsg, wire, tampered: string;
begin
  TlsMakeSelfSignedCert('Matrix Root', [], [], rootCert, rootKey, tkEd25519, 3650);
  TlsMakeSignedCert('Matrix Int', [], [], true, 1, rootCert, rootKey, intCert, intKey, tkEcP256);
  TlsMakeSignedCert('matrix.local', ['matrix.local'], ['127.0.0.1'], false, -1,
                    intCert, intKey, leafCert, leafKey, tkEcP256);

  store := TTlsRootStore.Create;
  store.LoadPem(rootCert);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(leafCert + intCert, leafKey);
  srvCfg.AlpnProtocols := ['h2', 'http/1.1'];
  try
    { 1. All 3 cipher suites + ALPN + KeyUpdate + 45 KB multi-record + 1-byte drip }
    bigMsg := Pattern(45000);
    for i := 0 to High(Suites) do
    begin
      cliCfg := TTlsClientConfig.Create;
      cliCfg.RootStore := store;
      cliCfg.CipherSuites := [Suites[i]];
      cliCfg.AlpnProtocols := ['http/1.1', 'h2'];
      cli := TTlsEngine.CreateClient('matrix.local', cliCfg);
      srv := TTlsEngine.CreateServer(srvCfg);
      try
        cli.StartClient;
        PumpPair(cli, srv, i = 2); { i=2 drips 1 byte at a time! }
        cli.WritePlaintextStr('ping-' + IntToStr(i));
        PumpPair(cli, srv);
        cli.RequestKeyUpdate(true);
        PumpPair(cli, srv);
        srv.WritePlaintextStr(bigMsg);
        cli.WritePlaintextStr('after-ku');
        PumpPair(cli, srv);
        Writeln('suite ', TlsCipherSuiteName(cli.CipherSuite),
                ' grp=', IntToHex(cli.NegotiatedGroup, 4),
                ' alpn=', cli.NegotiatedAlpn,
                ' sni=', srv.ServerName,
                ' msg=', srv.TakePlaintext = ('ping-' + IntToStr(i) + 'after-ku'),
                ' big=', cli.TakePlaintext = bigMsg);
      finally
        cli.Free;
        srv.Free;
        cliCfg.Free;
      end;
    end;

    { 2. HelloRetryRequest: client sends X25519 share, server requires P-256 }
    srvCfg.SupportedGroups := [TLS_GROUP_SECP256R1];
    cliCfg := TTlsClientConfig.Create;
    cliCfg.RootStore := store;
    cliCfg.SupportedGroups := [TLS_GROUP_X25519, TLS_GROUP_SECP256R1];
    cliCfg.KeyShareGroups := [TLS_GROUP_X25519];
    cliCfg.CipherSuites := [TLS_AES_256_GCM_SHA384];
    cli := TTlsEngine.CreateClient('matrix.local', cliCfg);
    srv := TTlsEngine.CreateServer(srvCfg);
    try
      cli.StartClient;
      PumpPair(cli, srv);
      cli.WritePlaintextStr('hello-after-hrr');
      PumpPair(cli, srv);
      Writeln('hrr p256 ok: ',
        cli.HandshakeDone and srv.HandshakeDone and
        (cli.NegotiatedGroup = TLS_GROUP_SECP256R1) and
        (srv.TakePlaintext = 'hello-after-hrr'));
    finally
      cli.Free;
      srv.Free;
      cliCfg.Free;
      srvCfg.SupportedGroups := nil;
    end;

    { 3. RSA 2048-bit server certificate (RSA-PSS CertificateVerify + RSA PKCS#1 v1.5 cert) }
    srvCfg.LoadPem(RsaCertPem, RsaKeyPem);
    store.LoadPem(RsaCertPem);
    cliCfg := TTlsClientConfig.Create;
    cliCfg.RootStore := store;
    cliCfg.AlpnProtocols := ['http/1.1'];
    cli := TTlsEngine.CreateClient('rsa.test.local', cliCfg);
    srv := TTlsEngine.CreateServer(srvCfg);
    try
      cli.StartClient;
      PumpPair(cli, srv);
      cli.WritePlaintextStr('rsa-pss-ok');
      PumpPair(cli, srv);
      Writeln('rsa 2048 handshake ok: ',
        cli.HandshakeDone and (srv.TakePlaintext = 'rsa-pss-ok'));

      { 4. Ciphertext tamper rejection (bad_record_mac) }
      srv.WritePlaintextStr('secret payload');
      wire := srv.TakeOutbound;
      tampered := wire;
      tampered[Length(tampered) - 3] := Chr(Ord(tampered[Length(tampered) - 3]) xor $55);
      cli.FeedCiphertextStr(tampered);
      Writeln('tamper rejected: ', cli.Failed and not cli.HasPlaintext);
    finally
      cli.Free;
      srv.Free;
      cliCfg.Free;
    end;

    { 5. Truncation detection before close_notify }
    cliCfg := TTlsClientConfig.Create;
    cliCfg.RootStore := store;
    cliCfg.AlpnProtocols := ['http/1.1'];
    cli := TTlsEngine.CreateClient('rsa.test.local', cliCfg);
    srv := TTlsEngine.CreateServer(srvCfg);
    try
      cli.StartClient;
      PumpPair(cli, srv);
      srv.WritePlaintextStr('partial record');
      wire := srv.TakeOutbound;
      cli.FeedCiphertextStr(Copy(wire, 1, Length(wire) - 4));
      Writeln('truncation detected: ', not cli.NoteSocketEof and cli.Failed);
    finally
      cli.Free;
      srv.Free;
      cliCfg.Free;
    end;

    { 6. ALPN mismatch rejected }
    cliCfg := TTlsClientConfig.Create;
    cliCfg.RootStore := store;
    cliCfg.AlpnProtocols := ['spdy/3'];
    cli := TTlsEngine.CreateClient('rsa.test.local', cliCfg);
    srv := TTlsEngine.CreateServer(srvCfg);
    try
      cli.StartClient;
      PumpPair(cli, srv);
      Writeln('alpn mismatch rejected: ', srv.Failed and cli.Failed);
    finally
      cli.Free;
      srv.Free;
      cliCfg.Free;
    end;
  finally
    srvCfg.Free;
    store.Free;
  end;
end;

function AsyncTlsEchoServer(Listener: TSocket; SrvCfg: TTlsServerConfig): async;
var
  s: TSocket;
  tls: TTlsStream;
  chunk, total: string;
begin
  s := await NetAccept(Listener);
  NetClose(Listener);
  tls := await TlsAccept(s, SrvCfg, true);
  try
    total := '';
    while Length(total) < 50000 do
    begin
      chunk := tls.ReadSome;
      if chunk = '' then
        break;
      total := total + chunk;
    end;
    tls.WriteAll(total);
    tls.CloseNotify;
  finally
    tls.Free;
  end;
end;

function LoopTlsClientTask(Srv: TNetLoopServer; CliCfg: TTlsClientConfig): async;
var
  tls: TTlsStream;
  msg, got, chunk: string;
begin
  try
    msg := Pattern(35000);
    tls := await TlsConnect('127.0.0.1', Srv.BoundPort, CliCfg);
    try
      tls.WriteAll(msg + 'END');
      got := '';
      while Pos('END', got) = 0 do
      begin
        chunk := tls.ReadSome;
        if chunk = '' then
          break;
        got := got + chunk;
      end;
      tls.CloseNotify;
      Writeln('netloop tls echo ok: ', got = (msg + 'END'));
    finally
      tls.Free;
    end;
  finally
    Srv.Stop;
  end;
end;

procedure TestLiveSockets;
var
  certPem, keyPem, payload, got, chunk: string;
  store: TTlsRootStore;
  srvCfg: TTlsServerConfig;
  cliCfg: TTlsClientConfig;
  opt: TNetListenOpts;
  lst: TSocket;
  port: Integer;
  srvTask, loopTask: async;
  tls: TTlsStream;
  loopSrv: TNetLoopServer;
begin
  TlsMakeSelfSignedCert('loopback.local', ['localhost'], ['127.0.0.1'],
                        certPem, keyPem, tkEd25519, 30);
  store := TTlsRootStore.Create;
  store.LoadPem(certPem);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(certPem, keyPem);
  cliCfg := TTlsClientConfig.Create;
  cliCfg.RootStore := store;
  try
    { 1. netasync TlsConnect <-> TlsAccept }
    opt.ReuseAddr := true;
    opt.ReusePort := false;
    lst := NetListenTo('127.0.0.1', 0, 16, opt);
    port := NetBoundPort(lst);
    srvTask := Pool.Run(AsyncTlsEchoServer(lst, srvCfg));
    payload := Pattern(50000);
    tls := Wait(TlsConnect('127.0.0.1', port, cliCfg));
    try
      tls.RequestKeyUpdate(true);
      tls.WriteAll(payload);
      got := '';
      while true do
      begin
        chunk := tls.ReadSome;
        if chunk = '' then
          break;
        got := got + chunk;
      end;
      tls.CloseNotify;
      Writeln('netasync tls echo ok: ', (got = payload) and tls.Engine.PeerCloseNotify);
    finally
      tls.Free;
    end;
    Wait(srvTask);

    { 2. netloop TlsEnableLoop <-> TlsConnect }
    loopSrv := TNetLoopServer.Create(1);
    try
      loopSrv.Listen('127.0.0.1', 0);
      TlsEnableLoop(loopSrv, srvCfg);
      loopSrv.OnData := procedure(C: TLoopConn) => begin
        if C.InCount > 0 then
        begin
          C.Write(C.InText);
          C.Consume(C.InCount);
        end;
      end;
      loopTask := Pool.Run(LoopTlsClientTask(loopSrv, cliCfg));
      loopSrv.Run;
      Wait(loopTask);
    finally
      loopSrv.Free;
    end;
  finally
    cliCfg.Free;
    srvCfg.Free;
    store.Free;
  end;
end;

begin
  TestX509AndChains;
  TestSansIoMatrix;
  TestLiveSockets;
end.
