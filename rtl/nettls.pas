{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* nettls - TLS 1.3 (RFC 8446), ASN.1 DER / PEM, X.509v3 certificate parsing,
   RFC 5280 / RFC 6125 chain and hostname verification, OS root CA loading,
   self-signed and CA certificate generation, async task streams (netasync),
   and event-loop transport codecs (netloop). Needs --mode=objfpc.

   Cipher suites:
     TLS_AES_128_GCM_SHA256       ($1301)
     TLS_AES_256_GCM_SHA384       ($1302)
     TLS_CHACHA20_POLY1305_SHA256 ($1303)

   Key exchange:
     x25519 ($001D) and secp256r1 ($0017), including HelloRetryRequest.

   Authentication:
     Ed25519, ECDSA P-256, ECDSA P-384, RSA-PSS (SHA-256/384/512), plus
     RSA PKCS#1 v1.5 (SHA-256/384/512) inside X.509 certificate chains. *)
unit nettls;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses nettls_needs_mode_objfpc;
{$ELSE}

uses sysutils, hashes, crypto, netasync, netloop;

const
  TLS_AES_128_GCM_SHA256       = $1301;
  TLS_AES_256_GCM_SHA384       = $1302;
  TLS_CHACHA20_POLY1305_SHA256 = $1303;

  TLS_GROUP_SECP256R1 = $0017;
  TLS_GROUP_SECP384R1 = $0018;
  TLS_GROUP_X25519    = $001D;

  TLS_SIG_ECDSA_SECP256R1_SHA256 = $0403;
  TLS_SIG_ECDSA_SECP384R1_SHA384 = $0503;
  TLS_SIG_RSA_PSS_RSAE_SHA256    = $0804;
  TLS_SIG_RSA_PSS_RSAE_SHA384    = $0805;
  TLS_SIG_RSA_PSS_RSAE_SHA512    = $0806;
  TLS_SIG_ED25519                = $0807;

  TLS_KU_DIGITAL_SIGNATURE = $0001;
  TLS_KU_KEY_CERT_SIGN     = $0020;

type
  ETlsError = class(ENetError);

  TTlsKeyKind = (tkNone, tkEd25519, tkEcP256, tkEcP384, tkRsa);

  TTlsCertSigAlg = (
    csaUnknown,
    csaEd25519,
    csaEcdsaSha256,
    csaEcdsaSha384,
    csaRsaPkcs1Sha256,
    csaRsaPkcs1Sha384,
    csaRsaPkcs1Sha512,
    csaRsaPssSha256,
    csaRsaPssSha384,
    csaRsaPssSha512
  );

  TPemBlock = record
    LabelName: string;
    Der: string;
  end;
  TPemBlockArray = array of TPemBlock;

  TX509Cert = class;
  TX509CertArray = array of TX509Cert;

  TX509Cert = class
  public
    RawDer: string;
    TbsDer: string;
    SigAlg: TTlsCertSigAlg;
    SigValue: string;
    Version: Integer;
    SerialNumber: string;
    IssuerDer: string;
    SubjectDer: string;
    IssuerCN: string;
    SubjectCN: string;
    NotBefore: Int64;
    NotAfter: Int64;
    KeyKind: TTlsKeyKind;
    PublicKey: string;
    RsaExponent: string;
    DnsNames: array of string;
    IpAddrs: array of string;
    HasBasicConstraints: Boolean;
    IsCA: Boolean;
    HasPathLen: Boolean;
    PathLen: Integer;
    HasKeyUsage: Boolean;
    KeyUsageBits: Word;
    HasAnyEku: Boolean;
    HasServerAuthEku: Boolean;
    SubjectKeyId: string;
    AuthKeyId: string;
    class function TryParseDer(const Der: string; out Cert: TX509Cert): Boolean;
    class function ParseDer(const Der: string): TX509Cert;
    class function ParsePemChain(const Pem: string): TX509CertArray;
    function VerifySignedBy(Issuer: TX509Cert): Boolean;
    function MatchesHost(const Host: string): Boolean;
  end;

  TTlsPrivateKey = record
    Kind: TTlsKeyKind;
    PrivBytes: string;
    PubBytes: string;
    RsaExp: string;
  end;

  TTlsRootBucket = record
    Hash: Cardinal;
    Indices: array of Integer;
  end;

  TTlsRootStore = class
  private
    FCerts: TX509CertArray;
    FBuckets: array of TTlsRootBucket;
    procedure RebuildIndex;
    procedure IndexCert(Idx: Integer);
  public
    constructor Create;
    destructor Destroy; override;
    procedure AddCert(Cert: TX509Cert);
    function AddCertDer(const Der: string): Boolean;
    function LoadPem(const Pem: string): Integer;
    function LoadFile(const Path: string): Integer;
    function Count: Integer;
    function GetCert(Idx: Integer): TX509Cert;
    function VerifyChain(const Chain: array of TX509Cert; const HostName: string;
                         NowUnix: Int64; out ErrMsg: string): Boolean;
  end;

  TTlsClientConfig = class
  public
    RootStore: TTlsRootStore;
    InsecureSkipVerify: Boolean;
    AlpnProtocols: array of string;
    CipherSuites: array of Word;
    SupportedGroups: array of Word;
    KeyShareGroups: array of Word;
    VerifyTimeUnix: Int64;
  end;

  TTlsServerConfig = class
  private
    FCerts: TX509CertArray;
    FPrivKey: TTlsPrivateKey;
    procedure ClearCerts;
  public
    AlpnProtocols: array of string;
    CipherSuites: array of Word;
    SupportedGroups: array of Word;
    destructor Destroy; override;
    procedure LoadPem(const CertChainPem, KeyPem: string);
    procedure LoadFiles(const CertChainPath, KeyPath: string);
    function CertCount: Integer;
    function GetCert(Idx: Integer): TX509Cert;
    property PrivKey: TTlsPrivateKey read FPrivKey;
  end;

  TTlsRole = (trClient, trServer);

  TTlsState = (
    tsClientStart,
    tsClientWaitServerHello,
    tsClientWaitEncryptedExtensions,
    tsClientWaitCert,
    tsClientWaitCertVerify,
    tsClientWaitFinished,
    tsServerWaitClientHello,
    tsServerWaitClientHello2,
    tsServerWaitFinished,
    tsConnected,
    tsClosed,
    tsFailed
  );

  TTlsTrafficCipher = record
    Active: Boolean;
    Suite: Word;
    Alg: THashAlg;
    Secret: string;
    Key: string;
    Iv: string;
    Seq: QWord;
  end;

  (* Pure sans-I/O TLS 1.3 protocol engine (RFC 8446). *)
  TTlsEngine = class
  private
    FRole: TTlsRole;
    FState: TTlsState;
    FClientCfg: TTlsClientConfig;
    FServerCfg: TTlsServerConfig;
    FServerName: string;
    FNegotiatedAlpn: string;
    FCipherSuite: Word;
    FHashAlg: THashAlg;
    FNegotiatedGroup: Word;
    FHrrDone: Boolean;
    FMiddleboxCcsSent: Boolean;

    { Ephemeral ECDHE keys offered by client }
    FHasX25519Share: Boolean;
    FX25519Priv, FX25519Pub: string;
    FHasP256Share: Boolean;
    FP256Priv, FP256Pub: string;

    { Handshake transcript and key schedule }
    FTranscript: string;
    FHandshakeSecret: string;
    FMasterSecret: string;
    FClientHsSecret: string;
    FServerHsSecret: string;
    FClientAppSecret: string;
    FServerAppSecret: string;

    FReadCipher: TTlsTrafficCipher;
    FWriteCipher: TTlsTrafficCipher;

    { Wire and plaintext buffers }
    FInBuf: string;
    FInOff: Integer;
    FHsBuf: string;
    FOutBuf: string;
    FAppBuf: string;

    FPeerChain: TX509CertArray;
    FPeerCloseNotify: Boolean;
    FCloseNotifySent: Boolean;
    FKeyUpdateAnswered: Boolean; { an answer to a KeyUpdate is in FOutBuf, with no data after it }
    FFailed: Boolean;
    FFailReason: string;
    FFailAlert: Byte;

    procedure ClearPeerChain;
    procedure Fail(AlertDesc: Byte; const Msg: string);
    procedure QueueRawRecord(ContentType: Byte; const Payload: string);
    procedure QueueEncryptedRecord(InnerType: Byte; const Payload: string);
    procedure QueueAlert(Level, Desc: Byte);
    procedure QueueDummyCcs;
    procedure SetupCipher(var C: TTlsTrafficCipher; Suite: Word; const Secret: string);
    function SealRecord(var C: TTlsTrafficCipher; InnerType: Byte; const Content: string): string;
    function OpenRecord(var C: TTlsTrafficCipher; const Header5, Ciphertext: string;
                        out InnerType: Byte; out Content: string): Boolean;
    function SuiteHash(Suite: Word): THashAlg;
    function SuiteKeyLen(Suite: Word): Integer;
    function IsSuiteAllowedClient(Suite: Word): Boolean;
    function ChooseServerSuite(const ClientSuites: array of Word; out Chosen: Word): Boolean;
    function ChooseServerAlpn(const ClientAlpns: array of string): string;

    procedure AppendHandshakeAndQueue(MsgType: Byte; const Body: string; Encrypted: Boolean);
    procedure DeriveHandshakeKeys(const SharedSecret: string);
    procedure DeriveApplicationKeys(const TranscriptAtServerFinished: string);

    procedure BuildAndSendClientHello(ForHrrGroup: Word);
    procedure ProcessHandshakeBytes(const Data: string);
    procedure HandleHandshakeMsg(MsgType: Byte; const Body, FullMsg: string);
    procedure ClientOnServerHello(const Body, FullMsg: string);
    procedure ClientOnEncryptedExtensions(const Body: string);
    procedure ClientOnCertificate(const Body: string);
    procedure ClientOnCertificateVerify(const Body, PreVerifyTranscript: string);
    procedure ClientOnFinished(const Body, PreFinishedTranscript: string);
    procedure ServerOnClientHello(const Body, FullMsg: string);
    procedure ServerOnFinished(const Body, PreFinishedTranscript: string);
    procedure OnPostHandshakeMsg(MsgType: Byte; const Body: string);
    function GetHandshakeDone: Boolean;
  public
    constructor CreateClient(const ServerName: string; Config: TTlsClientConfig = nil);
    constructor CreateServer(Config: TTlsServerConfig);
    destructor Destroy; override;

    procedure StartClient;
    function FeedCiphertext(P: Pointer; Len: Integer): Boolean;
    function FeedCiphertextStr(const S: string): Boolean;
    function HasOutbound: Boolean;
    function TakeOutbound: string;
    function HasPlaintext: Boolean;
    function PeekPlaintextCount: Integer;
    function TakePlaintext(MaxBytes: Integer = MaxInt): string;
    function ReadPlaintextInto(Buf: Pointer; MaxBytes: Integer): Integer;
    procedure WritePlaintext(P: Pointer; Len: Integer);
    procedure WritePlaintextStr(const S: string);
    procedure RequestKeyUpdate(RequestPeer: Boolean = true);
    procedure SendCloseNotify;
    function NoteSocketEof: Boolean;
    function PeerCert: TX509Cert;

    property Role: TTlsRole read FRole;
    property HandshakeDone: Boolean read GetHandshakeDone;
    property Failed: Boolean read FFailed;
    property FailureReason: string read FFailReason;
    property FailureAlert: Byte read FFailAlert;
    property PeerCloseNotify: Boolean read FPeerCloseNotify;
    property CipherSuite: Word read FCipherSuite;
    property NegotiatedGroup: Word read FNegotiatedGroup;
    property ServerName: string read FServerName;
    property NegotiatedAlpn: string read FNegotiatedAlpn;
  end;

  (* Task-parking / blocking TLS 1.3 stream over a TSocket (netasync).
     One task may read (ReadInto, ReadSome) while others write (WritePtr,
     WriteAll, RequestKeyUpdate, CloseNotify), on any threads: what one call
     writes is not cut by another's, up to 1 MB. A write that fails, or whose
     task is cancelled while it sends, ends the sending: a record may have
     left in part, so every later write raises ETlsError. Free it once no
     task uses it. *)
  TTlsStream = class
  private
    FSock: TSocket;
    FOwnsSocket: Boolean;
    FEngine: TTlsEngine;
    FOwnsClientCfg: TTlsClientConfig;
    { FLock: the engine, and the fields below. Never held in a socket call. }
    FLock: Pointer;
    FTurn: Pointer;            { the writers that wait for their bytes to go }
    FWaiting: Integer;         { how many }
    FSending: Boolean;         { a task is sending what it took from the engine }
    FSendFailed: Boolean;
    FSealed, FSent: Int64;     { writes in the engine's output so far / sent }
    procedure SendQueued(Mine: Int64);
    procedure FlushOutbound;
    procedure PumpOnce;
  public
    constructor Create(Sock: TSocket; Engine: TTlsEngine; OwnsSocket: Boolean = true);
    destructor Destroy; override;
    procedure Handshake;
    function ReadInto(Buf: Pointer; Max: Integer): Integer;
    function ReadSome(Max: Integer = 16384): string;
    procedure WritePtr(Buf: Pointer; Len: Integer);
    procedure WriteAll(const S: string);
    procedure RequestKeyUpdate(RequestPeer: Boolean = true);
    procedure CloseNotify;
    function PeerCert: TX509Cert;
    function ServerName: string;
    function Alpn: string;
    function CipherSuite: Word;
    function NegotiatedGroup: Word;
    property Socket: TSocket read FSock;
    property OwnsSocket: Boolean read FOwnsSocket write FOwnsSocket;
    property Engine: TTlsEngine read FEngine;
  end;

  (* Per-connection TLS 1.3 wire filter for netloop's TLoopConn. *)
  TTlsLoopCodec = class(TLoopCodec)
  private
    FEngine: TTlsEngine;
    procedure FlushToConn(C: TLoopConn);
  public
    constructor Create(Config: TTlsServerConfig);
    destructor Destroy; override;
    function OnRecv(C: TLoopConn; P: Pointer; N: Integer): Boolean; override;
    procedure OnSend(C: TLoopConn; P: Pointer; N: Integer); override;
    procedure OnClosing(C: TLoopConn); override;
    property Engine: TTlsEngine read FEngine;
  end;

{ PEM & ASN.1 / X.509 helpers }
function PemDecodeBlocks(const Pem: string): TPemBlockArray;
function PemEncodeBlock(const LabelName, Der: string): string;
function TlsLoadPrivateKeyPem(const Pem: string): TTlsPrivateKey;
function TlsUnixNow: Int64;

procedure TlsMakeSelfSignedCert(const CommonName: string;
  const DnsNames, IpAddrs: array of string;
  out CertPem, KeyPem: string;
  KeyKind: TTlsKeyKind = tkEcP256;
  ValidDays: Integer = 365);

procedure TlsMakeSignedCert(const CommonName: string;
  const DnsNames, IpAddrs: array of string;
  IsCA: Boolean; PathLen: Integer;
  const IssuerCertPem, IssuerKeyPem: string;
  out CertPem, KeyPem: string;
  KeyKind: TTlsKeyKind = tkEcP256;
  ValidBeforeSec: Int64 = -3600;
  ValidAfterSec: Int64 = 86400 * 365);

{ Process-wide cached system root CA store }
function TlsSystemRoots: TTlsRootStore;

{ TLS 1.3 Key Schedule primitives (exposed for RFC 8448 vector testing too) }
function TlsHkdfExpandLabel(Alg: THashAlg; const Secret, LabelStr, Context: string;
                            Len: Integer): string;
function TlsDeriveSecret(Alg: THashAlg; const Secret, LabelStr, TranscriptHash: string): string;
function TlsCipherSuiteName(Suite: Word): string;

{ Async & Direct connection entry points }
function TlsConnect(const Host: string; Port: Integer;
                    Config: TTlsClientConfig = nil): async TTlsStream;
function TlsConnectSocket(Sock: TSocket; const ServerName: string;
                          Config: TTlsClientConfig = nil;
                          OwnsSocket: Boolean = true): async TTlsStream;
function TlsAccept(Sock: TSocket; Config: TTlsServerConfig;
                   OwnsSocket: Boolean = true): async TTlsStream;
function TlsAcceptDirect(Sock: TSocket; Config: TTlsServerConfig;
                         OwnsSocket: Boolean = true): TTlsStream;

{ Attaches TLS 1.3 decoding/encoding to every accepted TLoopConn of Server }
procedure TlsEnableLoop(Server: TNetLoopServer; Config: TTlsServerConfig);

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

{ ---- Platform clock, file reading, atomics, and Windows crypt32 ---- }

function pas_in_task: LongInt; cdecl; external name '__pas_in_task';
function pas_mutex_new: Pointer; cdecl; external name '__pas_mutex_new';
procedure pas_mutex_lock(m: Pointer); cdecl; external name '__pas_mutex_lock';
procedure pas_mutex_unlock(m: Pointer); cdecl; external name '__pas_mutex_unlock';
procedure pas_mutex_free(m: Pointer); cdecl; external name '__pas_mutex_free';
function pas_waitq_new: Pointer; cdecl; external name '__pas_waitq_new';
procedure pas_waitq_free(q: Pointer); cdecl; external name '__pas_waitq_free';
procedure pas_waitq_wait(q, m: Pointer); cdecl; external name '__pas_waitq_wait';
procedure pas_waitq_broadcast(q: Pointer); cdecl; external name '__pas_waitq_broadcast';

{$IFDEF MSWINDOWS}
type
  TCertContext = record
    dwCertEncodingType: Cardinal;
    pbCertEncoded: Pointer;
    cbCertEncoded: Cardinal;
    pCertInfo: Pointer;
    hCertStore: Pointer;
  end;
  PCertContext = ^TCertContext;

procedure GetSystemTimeAsFileTime(var ft: QWord);
  cdecl; external 'kernel32' name 'GetSystemTimeAsFileTime';
function CertOpenSystemStoreA(hProv: PtrUInt; szSubsystemProtocol: PAnsiChar): Pointer;
  cdecl; external 'crypt32' name 'CertOpenSystemStoreA';
function CertEnumCertificatesInStore(hCertStore: Pointer; pPrevCertContext: PCertContext): PCertContext;
  cdecl; external 'crypt32' name 'CertEnumCertificatesInStore';
function CertCloseStore(hCertStore: Pointer; dwFlags: Cardinal): LongInt;
  cdecl; external 'crypt32' name 'CertCloseStore';
{$ELSE}
function c_time(t: Pointer): Int64; cdecl; external 'c' name 'time';
{$ENDIF}

function c_fopen(path, mode: PAnsiChar): Pointer; cdecl; external 'c' name 'fopen';
function c_fread(buf: Pointer; size, count: PtrUInt; f: Pointer): PtrUInt; cdecl; external 'c' name 'fread';
function c_fclose(f: Pointer): LongInt; cdecl; external 'c' name 'fclose';

function ReadWholeFile(const Path: string; out Data: string): Boolean;
var
  f: Pointer;
  buf: array[0..16383] of Byte;
  got: PtrUInt;
  total, cap: Integer;
begin
  Result := false;
  Data := '';
  if Path = '' then
    exit;
  unsafe
    f := c_fopen(PAnsiChar(Path), 'rb');
    if f = nil then
      exit;
    total := 0;
    cap := 0;
    while true do
    begin
      got := c_fread(@buf[0], 1, SizeOf(buf), f);
      if got = 0 then
        break;
      if total + Integer(got) > cap then
      begin
        if cap < 16384 then cap := 16384;
        while cap < total + Integer(got) do
          cap := cap * 2;
        SetLength(Data, cap);
      end;
      Move(buf[0], Data[total + 1], Integer(got));
      total := total + Integer(got);
    end;
    c_fclose(f);
  end;
  SetLength(Data, total);
  Result := true;
end;

function TlsUnixNow: Int64;
{$IFDEF MSWINDOWS}
var
  ft: QWord;
begin
  unsafe
  ft := 0;
  GetSystemTimeAsFileTime(ft);
  Result := Int64(ft div QWord(10000000)) - Int64(11644473600);
  end;
end;
{$ELSE}
begin
  unsafe
  Result := c_time(nil);
  end;
end;
{$ENDIF}

function TlsCipherSuiteName(Suite: Word): string;
begin
  case Suite of
    TLS_AES_128_GCM_SHA256:       Result := 'TLS_AES_128_GCM_SHA256';
    TLS_AES_256_GCM_SHA384:       Result := 'TLS_AES_256_GCM_SHA384';
    TLS_CHACHA20_POLY1305_SHA256: Result := 'TLS_CHACHA20_POLY1305_SHA256';
  else
    Result := '0x' + IntToHex(Suite, 4);
  end;
end;

{ ---- Byte / Big-endian helpers ---- }

function PutU16(V: Word): string;
begin
  SetLength(Result, 2);
  Result[1] := Chr((V shr 8) and $FF);
  Result[2] := Chr(V and $FF);
end;

function PutU24(V: Integer): string;
begin
  SetLength(Result, 3);
  Result[1] := Chr((V shr 16) and $FF);
  Result[2] := Chr((V shr 8) and $FF);
  Result[3] := Chr(V and $FF);
end;

{ (the caller has compared the message's length with where it reads) }
function GetU16(const S: string; Idx: Integer): Word;
  requires (Idx >= 1) and (Idx <= Length(S) - 1);
  modifies nothing;
begin
  Result := (Word(Ord(S[Idx])) shl 8) or Word(Ord(S[Idx + 1]));
end;

function GetU24(const S: string; Idx: Integer): Integer;
  requires (Idx >= 1) and (Idx <= Length(S) - 2);
  ensures (Result >= 0) and (Result <= $FFFFFF);
  modifies nothing;
begin
  Result := (Integer(Ord(S[Idx])) shl 16) or
            (Integer(Ord(S[Idx + 1])) shl 8) or
            Integer(Ord(S[Idx + 2]));
end;

function RepeatChar(Ch: AnsiChar; Count: Integer): string;
var
  i: Integer;
begin
  if Count <= 0 then
    exit('');
  SetLength(Result, Count);
  for i := 1 to Count do
    Result[i] := Ch;
end;

{ ---- PEM encoding & decoding ---- }

function PemDecodeBlocks(const Pem: string): TPemBlockArray;
const
  BeginTag = '-----BEGIN ';
  EndPrefix = '-----END ';
  Dashes = '-----';
var
  posIdx, n, bStart, bEnd, lblEnd, eStart, eEnd, i, cleanLen, outCount: Integer;
  lbl, endMarker, b64, der: string;
  ch: AnsiChar;
begin
  Result := nil;
  outCount := 0;
  n := Length(Pem);
  posIdx := 1;
  while posIdx <= n do
  begin
    bStart := posIdx;
    while (bStart + Length(BeginTag) - 1 <= n) and
          (Copy(Pem, bStart, Length(BeginTag)) <> BeginTag) do
      Inc(bStart);
    if bStart + Length(BeginTag) - 1 > n then
      break;
    lblEnd := bStart + Length(BeginTag);
    while (lblEnd + 4 <= n) and (Copy(Pem, lblEnd, 5) <> Dashes) do
    begin
      if (Pem[lblEnd] = #10) or (Pem[lblEnd] = #13) then
        break;
      Inc(lblEnd);
    end;
    if (lblEnd + 4 > n) or (Copy(Pem, lblEnd, 5) <> Dashes) then
    begin
      posIdx := bStart + Length(BeginTag);
      continue;
    end;
    lbl := Copy(Pem, bStart + Length(BeginTag), lblEnd - (bStart + Length(BeginTag)));
    bEnd := lblEnd + 5;
    endMarker := EndPrefix + lbl + Dashes;
    eStart := bEnd;
    while (eStart + Length(endMarker) - 1 <= n) and
          (Copy(Pem, eStart, Length(endMarker)) <> endMarker) do
      Inc(eStart);
    if eStart + Length(endMarker) - 1 > n then
      break;
    eEnd := eStart + Length(endMarker);

    SetLength(b64, eStart - bEnd);
    cleanLen := 0;
    for i := bEnd to eStart - 1 do
    begin
      ch := Pem[i];
      if (ch <> ' ') and (ch <> #9) and (ch <> #10) and (ch <> #13) then
      begin
        Inc(cleanLen);
        b64[cleanLen] := ch;
      end;
    end;
    SetLength(b64, cleanLen);
    if Base64Decode(b64, der) then
    begin
      SetLength(Result, outCount + 1);
      Result[outCount].LabelName := lbl;
      Result[outCount].Der := der;
      Inc(outCount);
    end;
    posIdx := eEnd;
  end;
end;

function PemEncodeBlock(const LabelName, Der: string): string;
var
  b64: string;
  i, n: Integer;
begin
  b64 := Base64Encode(Der);
  Result := '-----BEGIN ' + LabelName + '-----' + #10;
  i := 1;
  n := Length(b64);
  while i <= n do
  begin
    invariant i >= 1;
    Result := Result + Copy(b64, i, 64) + #10;
    if i > n - 64 then
      break;
    i := i + 64;
  end;
  Result := Result + '-----END ' + LabelName + '-----' + #10;
end;

{ ---- ASN.1 DER Reader & Writer ---- }

const
  OID_RSA_ENCRYPTION        = #$2A#$86#$48#$86#$F7#$0D#$01#$01#$01;
  OID_RSA_PSS               = #$2A#$86#$48#$86#$F7#$0D#$01#$01#$0A;
  OID_SHA256_WITH_RSA       = #$2A#$86#$48#$86#$F7#$0D#$01#$01#$0B;
  OID_SHA384_WITH_RSA       = #$2A#$86#$48#$86#$F7#$0D#$01#$01#$0C;
  OID_SHA512_WITH_RSA       = #$2A#$86#$48#$86#$F7#$0D#$01#$01#$0D;
  OID_SHA256                = #$60#$86#$48#$01#$65#$03#$04#$02#$01;
  OID_SHA384                = #$60#$86#$48#$01#$65#$03#$04#$02#$02;
  OID_SHA512                = #$60#$86#$48#$01#$65#$03#$04#$02#$03;
  OID_EC_PUBLIC_KEY         = #$2A#$86#$48#$CE#$3D#$02#$01;
  OID_SECP256R1             = #$2A#$86#$48#$CE#$3D#$03#$01#$07;
  OID_SECP384R1             = #$2B#$81#$04#$00#$22;
  OID_ECDSA_WITH_SHA256     = #$2A#$86#$48#$CE#$3D#$04#$03#$02;
  OID_ECDSA_WITH_SHA384     = #$2A#$86#$48#$CE#$3D#$04#$03#$03;
  OID_ED25519               = #$2B#$65#$70;
  OID_COMMON_NAME           = #$55#$04#$03;
  OID_EXT_SKI               = #$55#$1D#$0E;
  OID_EXT_KEY_USAGE         = #$55#$1D#$0F;
  OID_EXT_SAN               = #$55#$1D#$11;
  OID_EXT_BASIC_CONSTRAINTS = #$55#$1D#$13;
  OID_EXT_AKI               = #$55#$1D#$23;
  OID_EXT_EKU               = #$55#$1D#$25;
  OID_EXT_ANY_EKU           = #$55#$1D#$25#$00;
  OID_KP_SERVER_AUTH        = #$2B#$06#$01#$05#$05#$07#$03#$01;

{ The element of Buf[PosIdx..EndIdx] at PosIdx. When it is one, its value is
  Buf[ValStart..ValStart + ValLen - 1], inside EndIdx, and PosIdx is after it. }
function DerReadTLV(const Buf: string; var PosIdx: Integer; EndIdx: Integer;
                    out Tag: Byte; out ValStart, ValLen, RawStart, RawLen: Integer): Boolean;
  requires EndIdx <= Length(Buf);
  requires EndIdx < MaxInt;
  ensures Result implies ((ValStart >= 3) and (ValLen >= 0) and (ValLen <= EndIdx - ValStart + 1));
  ensures Result implies ((PosIdx = ValStart + ValLen) and (PosIdx > old(PosIdx)));
  ensures Result implies ((RawStart = old(PosIdx)) and (RawStart >= 1) and (RawLen = PosIdx - RawStart));
  modifies nothing;
var
  lenByte, numOctets, i: Integer;
  v: Int64;
begin
  Result := false;
  Tag := 0;
  ValStart := 0;
  ValLen := 0;
  RawStart := PosIdx;
  RawLen := 0;
  if (PosIdx < 1) or (PosIdx >= EndIdx) then
    exit;
  Tag := Ord(Buf[PosIdx]);
  Inc(PosIdx);
  lenByte := Ord(Buf[PosIdx]);
  Inc(PosIdx);
  if lenByte < 128 then
    ValLen := lenByte
  else
  begin
    numOctets := lenByte and $7F;
    if (numOctets < 1) or (numOctets > 4) or (numOctets > EndIdx - PosIdx + 1) then
      exit;
    { Reject non-minimal DER lengths }
    if Ord(Buf[PosIdx]) = 0 then
      exit;
    v := 0;
    for i := 1 to numOctets do
    begin
      invariant PosIdx = old(PosIdx) + 1 + i;
      invariant (v >= 0) and ((i = 1) implies (v = 0)) and ((i = 2) implies (v < $100)) and
        ((i = 3) implies (v < $10000)) and ((i = 4) implies (v < $1000000));
      v := v * 256 + Ord(Buf[PosIdx]);
      Inc(PosIdx);
    end;
    if (v < 128) or (v > MaxInt div 2) then
      exit;
    ValLen := Integer(v);
  end;
  if ValLen > EndIdx - PosIdx + 1 then
    exit;
  ValStart := PosIdx;
  PosIdx := PosIdx + ValLen;
  RawLen := PosIdx - RawStart;
  Result := true;
end;

function DerReadUnsignedInt(const Buf: string; var PosIdx: Integer; EndIdx: Integer;
                            out Val: string): Boolean;
  requires EndIdx <= Length(Buf);
  requires EndIdx < MaxInt;
  ensures Result implies ((Length(Val) >= 1) and (PosIdx > old(PosIdx)));
  modifies nothing;
var
  tag: Byte;
  vs, vl, rs, rl: Integer;
begin
  Result := false;
  Val := '';
  if not DerReadTLV(Buf, PosIdx, EndIdx, tag, vs, vl, rs, rl) then
    exit;
  if (tag <> $02) or (vl < 1) then
    exit;
  { Must not be negative }
  if (Ord(Buf[vs]) and $80) <> 0 then
    exit;
  { Strip leading zero padding byte if present }
  if (vl > 1) and (Ord(Buf[vs]) = 0) then
  begin
    if (Ord(Buf[vs + 1]) and $80) = 0 then
      exit;
    Val := Copy(Buf, vs + 1, vl - 1);
  end
  else
    Val := Copy(Buf, vs, vl);
  Result := true;
end;

function DerReadSmallInt(const Buf: string; var PosIdx: Integer; EndIdx: Integer;
                         out N: Integer): Boolean;
  requires EndIdx <= Length(Buf);
  requires EndIdx < MaxInt;
  ensures N >= 0;
  ensures Result implies (PosIdx > old(PosIdx));
  modifies nothing;
var
  s: string;
  i: Integer;
  v: Int64;
begin
  Result := false;
  N := 0;
  if not DerReadUnsignedInt(Buf, PosIdx, EndIdx, s) then
    exit;
  if Length(s) > 4 then
    exit;
  v := 0;
  for i := 1 to Length(s) do
  begin
    invariant (v >= 0) and ((i = 1) implies (v = 0)) and ((i = 2) implies (v < $100)) and
      ((i = 3) implies (v < $10000)) and ((i = 4) implies (v < $1000000));
    v := v * 256 + Ord(s[i]);
  end;
  if v > MaxInt then
    exit;
  N := Integer(v);
  Result := true;
end;

function DerWrap(Tag: Byte; const Content: string): string;
var
  n: Integer;
  hdr: string;
begin
  n := Length(Content);
  if n < 128 then
  begin
    SetLength(hdr, 2);
    hdr[1] := Chr(Tag);
    hdr[2] := Chr(n);
  end
  else if n < 256 then
  begin
    SetLength(hdr, 3);
    hdr[1] := Chr(Tag);
    hdr[2] := #$81;
    hdr[3] := Chr(n);
  end
  else if n < 65536 then
  begin
    SetLength(hdr, 4);
    hdr[1] := Chr(Tag);
    hdr[2] := #$82;
    hdr[3] := Chr((n shr 8) and $FF);
    hdr[4] := Chr(n and $FF);
  end
  else
  begin
    SetLength(hdr, 5);
    hdr[1] := Chr(Tag);
    hdr[2] := #$83;
    hdr[3] := Chr((n shr 16) and $FF);
    hdr[4] := Chr((n shr 8) and $FF);
    hdr[5] := Chr(n and $FF);
  end;
  Result := hdr + Content;
end;

function DerIntBytes(const UnsignedBE: string): string;
var
  idx, n: Integer;
  body: string;
begin
  n := Length(UnsignedBE);
  idx := 1;
  while (idx < n) and (UnsignedBE[idx] = #0) do
  begin
    invariant (idx >= 1) and ((n > 0) implies (idx <= n));
    decreases n - idx;
    Inc(idx);
  end;
  if n = 0 then
    body := #0
  else
  begin
    body := Copy(UnsignedBE, idx, n - idx + 1);
    if (Ord(body[1]) and $80) <> 0 then
      body := #0 + body;
  end;
  Result := DerWrap($02, body);
end;

function DerSmallInt(N: Integer): string;
var
  s: string;
begin
  if N < 0 then
    raise ETlsError.Create('nettls: negative DER integer');
  if N = 0 then
    exit(DerWrap($02, #0));
  s := '';
  while N > 0 do
  begin
    s := Chr(N and $FF) + s;
    N := N shr 8;
  end;
  Result := DerIntBytes(s);
end;

function DerOid(const RawOid: string): string;
begin
  Result := DerWrap($06, RawOid);
end;

function DerBitString(const Bytes: string; UnusedBits: Byte = 0): string;
begin
  Result := DerWrap($03, Chr(UnusedBits) + Bytes);
end;

function DerOctetString(const Bytes: string): string;
begin
  Result := DerWrap($04, Bytes);
end;

function DerUtf8String(const S: string): string;
begin
  Result := DerWrap($0C, S);
end;

function DerNull: string;
begin
  Result := #$05#$00;
end;

function DerBoolean(B: Boolean): string;
begin
  if B then
    Result := #$01#$01#$FF
  else
    Result := #$01#$01#$00;
end;

{ ---- Civil UTC Date <-> Unix Epoch Seconds (Howard Hinnant algorithm) ---- }

function DaysFromCivil(Y, M, D: Integer): Int64;
  requires (Y >= 0) and (Y <= 9999) and (M >= 1) and (M <= 12) and (D >= 1) and (D <= 31);
  ensures (Result >= -719560) and (Result <= 2932928);
  modifies nothing;
var
  yr, era, yoe, doy, doe: Int64;
  mo: Integer;
begin
  yr := Y;
  if M <= 2 then
    Dec(yr);
  if yr >= 0 then
    era := yr div 400
  else
    era := (yr - 399) div 400;
  yoe := yr - era * 400;
  if M > 2 then
    mo := M - 3
  else
    mo := M + 9;
  doy := (153 * Int64(mo) + 2) div 5 + Int64(D) - 1;
  doe := yoe * 365 + (yoe div 4) - (yoe div 100) + doy;
  Result := era * 146097 + doe - 719468;
end;

{ the 400 years that day Zz (0: 1 March of the year 0) is in }
function EraOfDay(Zz: Int64): Int64;
  requires (Zz >= -60) and (Zz <= 3652364);
  ensures (Result >= -1) and (Result <= 24) and ((Zz >= 0) implies (Result >= 0));
  ensures (Zz - Result * 146097 >= 0) and (Zz - Result * 146097 <= 146096);
  modifies nothing;
begin
  if Zz >= 0 then
    Result := Zz div 146097
  else
    Result := (Zz - 146096) div 146097;
end;

{ the year of an era that its day Doe is in }
function YearOfEra(Doe: Int64): Int64;
  requires (Doe >= 0) and (Doe <= 146096);
  ensures (Result >= 0) and (Result <= 399) and ((Doe >= 146037) implies (Result = 399));
  modifies nothing;
begin
  Result := (Doe - (Doe div 1460) + (Doe div 36524) - (Doe div 146096)) div 365;
end;

{ (the days of the years 0 to 9999, which is what a certificate can hold) }
procedure CivilFromDays(Z: Int64; out Y, M, D: Integer);
  requires (Z >= -719528) and (Z <= 2932896);
  ensures (Y >= -1) and (Y <= 10000);
  modifies nothing;
var
  zz, era, doe, yoe, doy, mp: Int64;
begin
  zz := Z + 719468;
  era := EraOfDay(zz);
  doe := zz - era * 146097;
  yoe := YearOfEra(doe);
  Y := Integer(yoe + era * 400);
  doy := doe - (365 * yoe + (yoe div 4) - (yoe div 100));
  mp := (5 * doy + 2) div 153;
  D := Integer(doy - ((153 * mp + 2) div 5) + 1);
  if mp < 10 then
    M := Integer(mp + 3)
  else
    M := Integer(mp - 9);
  if M <= 2 then
    Inc(Y);
end;

function Parse2Digits(const S: string; Idx: Integer; out V: Integer): Boolean;
  requires (Idx >= 1) and (Idx <= Length(S) - 1);
  ensures (V >= 0) and (V <= 99);
  modifies nothing;
var
  c1, c2: AnsiChar;
begin
  c1 := S[Idx];
  c2 := S[Idx + 1];
  if (c1 < '0') or (c1 > '9') or (c2 < '0') or (c2 > '9') then
  begin
    V := 0;
    exit(false);
  end;
  V := (Ord(c1) - Ord('0')) * 10 + (Ord(c2) - Ord('0'));
  Result := true;
end;

function ParseAsn1Time(Tag: Byte; const S: string; out UnixSec: Int64): Boolean;
  modifies nothing;
var
  yr, hi, lo, mo, dy, hh, mm, ss, base: Integer;
begin
  Result := false;
  UnixSec := 0;
  if Tag = $17 then
  begin
    { UTCTime: YYMMDDHHMMSSZ (13 chars) }
    if (Length(S) <> 13) or (S[13] <> 'Z') then
      exit;
    if not Parse2Digits(S, 1, yr) then
      exit;
    if yr >= 50 then
      yr := 1900 + yr
    else
      yr := 2000 + yr;
    base := 3;
  end
  else if Tag = $18 then
  begin
    { GeneralizedTime: YYYYMMDDHHMMSSZ (15 chars) }
    if (Length(S) <> 15) or (S[15] <> 'Z') then
      exit;
    if not Parse2Digits(S, 1, hi) or not Parse2Digits(S, 3, lo) then
      exit;
    yr := hi * 100 + lo;
    base := 5;
  end
  else
    exit;
  if not Parse2Digits(S, base, mo) or
     not Parse2Digits(S, base + 2, dy) or
     not Parse2Digits(S, base + 4, hh) or
     not Parse2Digits(S, base + 6, mm) or
     not Parse2Digits(S, base + 8, ss) then
    exit;
  if (mo < 1) or (mo > 12) or (dy < 1) or (dy > 31) or
     (hh > 23) or (mm > 59) or (ss > 60) then
    exit;
  if ss = 60 then
    ss := 59;
  UnixSec := DaysFromCivil(yr, mo, dy) * 86400 + Int64(hh) * 3600 + Int64(mm) * 60 + ss;
  Result := true;
end;

function TwoDig(V: Integer): string;
begin
  Result := Chr(Ord('0') + ((V div 10) mod 10)) + Chr(Ord('0') + (V mod 10));
end;

function DerEncodeTime(UnixSec: Int64): string;
  requires (UnixSec >= -62167219200) and (UnixSec <= 253402300799);
var
  days, rem: Int64;
  y, m, d, hh, mm, ss: Integer;
  body: string;
begin
  if UnixSec >= 0 then
  begin
    days := UnixSec div 86400;
    rem := UnixSec mod 86400;
  end
  else
  begin
    days := (UnixSec - 86399) div 86400;
    rem := UnixSec - days * 86400;
  end;
  CivilFromDays(days, y, m, d);
  hh := Integer(rem div 3600);
  mm := Integer((rem mod 3600) div 60);
  ss := Integer(rem mod 60);
  if (y >= 1950) and (y <= 2049) then
  begin
    body := TwoDig(y mod 100) + TwoDig(m) + TwoDig(d) + TwoDig(hh) + TwoDig(mm) + TwoDig(ss) + 'Z';
    Result := DerWrap($17, body);
  end
  else
  begin
    body := TwoDig(y div 100) + TwoDig(y mod 100) + TwoDig(m) + TwoDig(d) +
            TwoDig(hh) + TwoDig(mm) + TwoDig(ss) + 'Z';
    Result := DerWrap($18, body);
  end;
end;

{ ---- X.509 Signature AlgorithmIdentifier & Name Parsing ---- }

function ParseRsaPssParams(const Buf: string; StartIdx, EndIdx: Integer;
                           out Alg: TTlsCertSigAlg): Boolean;
  requires (EndIdx <= Length(Buf)) and (EndIdx < MaxInt);
  modifies nothing;
var
  p, seqEnd, ctxPos, ctxEnd, algPos, algEnd, saltLen: Integer;
  tag, innerTag: Byte;
  vs, vl, rs, rl: Integer;
  hashAlg: THashAlg;
  oidBytes: string;
begin
  Result := false;
  Alg := csaUnknown;
  { Default per RFC 4055 is SHA-1 (unsupported for TLS 1.3 / modern X.509) }
  if StartIdx > EndIdx then
    exit;
  p := StartIdx;
  if not DerReadTLV(Buf, p, EndIdx, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  seqEnd := vs + vl - 1;
  p := vs;
  hashAlg := haSha1;
  saltLen := -1;
  while p <= seqEnd do
  begin
    invariant (p >= 1) and (seqEnd <= EndIdx);
    decreases seqEnd - p + 1;
    if not DerReadTLV(Buf, p, seqEnd, tag, vs, vl, rs, rl) then
      exit;
    ctxPos := vs;
    ctxEnd := vs + vl - 1;
    if tag = $A0 then
    begin
      { [0] HashAlgorithm ::= AlgorithmIdentifier }
      if not DerReadTLV(Buf, ctxPos, ctxEnd, innerTag, algPos, algEnd, rs, rl) or
         (innerTag <> $30) then
        exit;
      algEnd := algPos + algEnd - 1;
      if not DerReadTLV(Buf, algPos, algEnd, innerTag, vs, vl, rs, rl) or
         (innerTag <> $06) then
        exit;
      oidBytes := Copy(Buf, vs, vl);
      if oidBytes = OID_SHA256 then
        hashAlg := haSha256
      else if oidBytes = OID_SHA384 then
        hashAlg := haSha384
      else if oidBytes = OID_SHA512 then
        hashAlg := haSha512
      else
        exit;
    end
    else if tag = $A2 then
    begin
      { [2] saltLength INTEGER }
      if not DerReadSmallInt(Buf, ctxPos, ctxEnd, saltLen) then
        exit;
    end;
  end;
  case hashAlg of
    haSha256:
      begin
        if (saltLen >= 0) and (saltLen <> 32) then exit;
        Alg := csaRsaPssSha256;
        Result := true;
      end;
    haSha384:
      begin
        if (saltLen >= 0) and (saltLen <> 48) then exit;
        Alg := csaRsaPssSha384;
        Result := true;
      end;
    haSha512:
      begin
        if (saltLen >= 0) and (saltLen <> 64) then exit;
        Alg := csaRsaPssSha512;
        Result := true;
      end;
  end;
end;

function ParseSigAlgId(const Buf: string; SeqStart, SeqEnd: Integer;
                       out Alg: TTlsCertSigAlg): Boolean;
  requires (SeqEnd <= Length(Buf)) and (SeqEnd < MaxInt);
  modifies nothing;
var
  p, vs, vl, rs, rl: Integer;
  tag: Byte;
  oid: string;
begin
  Result := false;
  Alg := csaUnknown;
  p := SeqStart;
  if not DerReadTLV(Buf, p, SeqEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
    exit;
  oid := Copy(Buf, vs, vl);
  if oid = OID_ED25519 then
    Alg := csaEd25519
  else if oid = OID_ECDSA_WITH_SHA256 then
    Alg := csaEcdsaSha256
  else if oid = OID_ECDSA_WITH_SHA384 then
    Alg := csaEcdsaSha384
  else if oid = OID_SHA256_WITH_RSA then
    Alg := csaRsaPkcs1Sha256
  else if oid = OID_SHA384_WITH_RSA then
    Alg := csaRsaPkcs1Sha384
  else if oid = OID_SHA512_WITH_RSA then
    Alg := csaRsaPkcs1Sha512
  else if oid = OID_RSA_PSS then
  begin
    if not ParseRsaPssParams(Buf, p, SeqEnd, Alg) then
      exit;
  end;
  Result := true;
end;

function ExtractCommonName(const NameDer: string): string;
  requires Length(NameDer) < MaxInt;
  modifies nothing;
var
  p, endIdx, setPos, setEnd, atvPos, atvEnd: Integer;
  tag: Byte;
  vs, vl, rs, rl: Integer;
  oid: string;
begin
  Result := '';
  p := 1;
  endIdx := Length(NameDer);
  if not DerReadTLV(NameDer, p, endIdx, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  p := vs;
  endIdx := vs + vl - 1;
  while p <= endIdx do
  begin
    invariant (p >= 1) and (endIdx <= Length(NameDer));
    decreases endIdx - p + 1;
    if not DerReadTLV(NameDer, p, endIdx, tag, vs, vl, rs, rl) or (tag <> $31) then
      exit;
    setPos := vs;
    setEnd := vs + vl - 1;
    while setPos <= setEnd do
    begin
      invariant (setPos >= 1) and (setEnd <= endIdx);
      decreases setEnd - setPos + 1;
      if not DerReadTLV(NameDer, setPos, setEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
        exit;
      atvPos := vs;
      atvEnd := vs + vl - 1;
      if not DerReadTLV(NameDer, atvPos, atvEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
        continue;
      oid := Copy(NameDer, vs, vl);
      if (oid = OID_COMMON_NAME) and (atvPos <= atvEnd) then
      begin
        if DerReadTLV(NameDer, atvPos, atvEnd, tag, vs, vl, rs, rl) then
        begin
          Result := Copy(NameDer, vs, vl);
          exit;
        end;
      end;
    end;
  end;
end;

{ ---- TX509Cert ---- }

{ The SubjectPublicKeyInfo in Buf[SeqStart..SeqEnd], stored in Cert. }
function ParseSpki(const Buf: string; SeqStart, SeqEnd: Integer; Cert: TX509Cert): Boolean;
  requires (SeqEnd <= Length(Buf)) and (SeqEnd < MaxInt) and (Cert <> nil);
  modifies Cert.KeyKind, Cert.PublicKey, Cert.RsaExponent;
var
  p, algPos, algEnd, pkPos, pkEnd: Integer;
  tag: Byte;
  vs, vl, rs, rl: Integer;
  oid, curveOid, bitBytes: string;
begin
  Result := false;
  p := SeqStart;
  { AlgorithmIdentifier }
  if not DerReadTLV(Buf, p, SeqEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  algPos := vs;
  algEnd := vs + vl - 1;
  if not DerReadTLV(Buf, algPos, algEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
    exit;
  oid := Copy(Buf, vs, vl);
  curveOid := '';
  if oid = OID_EC_PUBLIC_KEY then
  begin
    if not DerReadTLV(Buf, algPos, algEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
      exit;
    curveOid := Copy(Buf, vs, vl);
  end;

  { subjectPublicKey BIT STRING }
  if not DerReadTLV(Buf, p, SeqEnd, tag, vs, vl, rs, rl) or (tag <> $03) or (vl < 2) then
    exit;
  if Ord(Buf[vs]) <> 0 then
    exit;
  bitBytes := Copy(Buf, vs + 1, vl - 1);

  if oid = OID_ED25519 then
  begin
    if Length(bitBytes) <> 32 then
      exit;
    Cert.KeyKind := tkEd25519;
    Cert.PublicKey := bitBytes;
    Result := true;
  end
  else if oid = OID_EC_PUBLIC_KEY then
  begin
    if (curveOid = OID_SECP256R1) and (Length(bitBytes) = 65) and (bitBytes[1] = #$04) then
    begin
      Cert.KeyKind := tkEcP256;
      Cert.PublicKey := bitBytes;
      Result := true;
    end
    else if (curveOid = OID_SECP384R1) and (Length(bitBytes) = 97) and (bitBytes[1] = #$04) then
    begin
      Cert.KeyKind := tkEcP384;
      Cert.PublicKey := bitBytes;
      Result := true;
    end
    else
    begin
      { Unsupported curve in a root bundle: parse cert metadata cleanly with tkNone }
      Cert.KeyKind := tkNone;
      Result := true;
    end;
  end
  else if oid = OID_RSA_ENCRYPTION then
  begin
    pkPos := 1;
    pkEnd := Length(bitBytes);
    if not DerReadTLV(bitBytes, pkPos, pkEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
      exit;
    pkPos := vs;
    pkEnd := vs + vl - 1;
    if not DerReadUnsignedInt(bitBytes, pkPos, pkEnd, Cert.PublicKey) then
      exit;
    if not DerReadUnsignedInt(bitBytes, pkPos, pkEnd, Cert.RsaExponent) then
      exit;
    Cert.KeyKind := tkRsa;
    Result := true;
  end
  else
  begin
    Cert.KeyKind := tkNone;
    Result := true;
  end;
end;

function FormatIpv4(const Raw4: string): string;
  requires Length(Raw4) = 4;
begin
  Result := IntToStr(Ord(Raw4[1])) + '.' + IntToStr(Ord(Raw4[2])) + '.' +
            IntToStr(Ord(Raw4[3])) + '.' + IntToStr(Ord(Raw4[4]));
end;

function ParseX509Extensions(const Buf: string; SeqStart, SeqEnd: Integer;
                             Cert: TX509Cert): Boolean;
var
  p, extPos, extEnd, valPos, valEnd, innerPos, innerEnd, n: Integer;
  tag: Byte;
  vs, vl, rs, rl: Integer;
  oid, extVal: string;
  critical: Boolean;
  unused, b0, b1: Byte;
  bits: Word;
begin
  Result := false;
  p := SeqStart;
  while p <= SeqEnd do
  begin
    if not DerReadTLV(Buf, p, SeqEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
      exit;
    extPos := vs;
    extEnd := vs + vl - 1;
    if not DerReadTLV(Buf, extPos, extEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
      exit;
    oid := Copy(Buf, vs, vl);
    critical := false;
    if not DerReadTLV(Buf, extPos, extEnd, tag, vs, vl, rs, rl) then
      exit;
    if tag = $01 then
    begin
      if vl <> 1 then
        exit;
      critical := Ord(Buf[vs]) <> 0;
      if not DerReadTLV(Buf, extPos, extEnd, tag, vs, vl, rs, rl) then
        exit;
    end;
    if tag <> $04 then
      exit;
    extVal := Copy(Buf, vs, vl);
    valPos := 1;
    valEnd := Length(extVal);

    if oid = OID_EXT_BASIC_CONSTRAINTS then
    begin
      if not DerReadTLV(extVal, valPos, valEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
        exit;
      Cert.HasBasicConstraints := true;
      innerPos := vs;
      innerEnd := vs + vl - 1;
      if innerPos <= innerEnd then
      begin
        if not DerReadTLV(extVal, innerPos, innerEnd, tag, vs, vl, rs, rl) then
          exit;
        if tag = $01 then
        begin
          if vl <> 1 then
            exit;
          Cert.IsCA := Ord(extVal[vs]) <> 0;
          if innerPos <= innerEnd then
          begin
            if not DerReadSmallInt(extVal, innerPos, innerEnd, Cert.PathLen) then
              exit;
            Cert.HasPathLen := true;
          end;
        end
        else if tag = $02 then
        begin
          innerPos := rs;
          if not DerReadSmallInt(extVal, innerPos, innerEnd, Cert.PathLen) then
            exit;
          Cert.HasPathLen := true;
        end;
      end;
    end
    else if oid = OID_EXT_KEY_USAGE then
    begin
      if not DerReadTLV(extVal, valPos, valEnd, tag, vs, vl, rs, rl) or
         (tag <> $03) or (vl < 1) then
        exit;
      unused := Ord(extVal[vs]);
      if unused > 7 then
        exit;
      Cert.HasKeyUsage := true;
      bits := 0;
      if vl >= 2 then
      begin
        b0 := Ord(extVal[vs + 1]);
        { RFC 5280 KeyUsage: bit 0 is MSB ($80) of first byte, bit 5 (keyCertSign) is $04 }
        if (b0 and $80) <> 0 then bits := bits or TLS_KU_DIGITAL_SIGNATURE;
        if (b0 and $04) <> 0 then bits := bits or TLS_KU_KEY_CERT_SIGN;
      end;
      if vl >= 3 then
      begin
        b1 := Ord(extVal[vs + 2]);
        if b1 <> 0 then
          bits := bits or $0100;
      end;
      Cert.KeyUsageBits := bits;
    end
    else if oid = OID_EXT_SAN then
    begin
      if not DerReadTLV(extVal, valPos, valEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
        exit;
      innerPos := vs;
      innerEnd := vs + vl - 1;
      while innerPos <= innerEnd do
      begin
        if not DerReadTLV(extVal, innerPos, innerEnd, tag, vs, vl, rs, rl) then
          exit;
        if tag = $82 then
        begin
          { dNSName [2] IA5String }
          n := Length(Cert.DnsNames);
          SetLength(Cert.DnsNames, n + 1);
          Cert.DnsNames[n] := LowerCase(Copy(extVal, vs, vl));
        end
        else if tag = $87 then
        begin
          { iPAddress [7] OCTET STRING (4 bytes IPv4 or 16 bytes IPv6) }
          if vl = 4 then
          begin
            n := Length(Cert.IpAddrs);
            SetLength(Cert.IpAddrs, n + 1);
            Cert.IpAddrs[n] := FormatIpv4(Copy(extVal, vs, 4));
          end;
        end;
      end;
    end
    else if oid = OID_EXT_EKU then
    begin
      if not DerReadTLV(extVal, valPos, valEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
        exit;
      Cert.HasAnyEku := true;
      innerPos := vs;
      innerEnd := vs + vl - 1;
      while innerPos <= innerEnd do
      begin
        if not DerReadTLV(extVal, innerPos, innerEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
          exit;
        if (Copy(extVal, vs, vl) = OID_KP_SERVER_AUTH) or
           (Copy(extVal, vs, vl) = OID_EXT_ANY_EKU) then
          Cert.HasServerAuthEku := true;
      end;
    end
    else if oid = OID_EXT_SKI then
    begin
      if DerReadTLV(extVal, valPos, valEnd, tag, vs, vl, rs, rl) and (tag = $04) then
        Cert.SubjectKeyId := Copy(extVal, vs, vl);
    end
    else if oid = OID_EXT_AKI then
    begin
      if DerReadTLV(extVal, valPos, valEnd, tag, vs, vl, rs, rl) and (tag = $30) then
      begin
        innerPos := vs;
        innerEnd := vs + vl - 1;
        while innerPos <= innerEnd do
        begin
          if not DerReadTLV(extVal, innerPos, innerEnd, tag, vs, vl, rs, rl) then
            break;
          if tag = $80 then
            Cert.AuthKeyId := Copy(extVal, vs, vl);
        end;
      end;
    end
    else if critical then
    begin
      { RFC 5280 section 4.2: unrecognized critical extension must fail validation.
        Keep HasAnyEku/critical marker by rejecting unknown critical extensions. }
      exit;
    end;
  end;
  Result := true;
end;

class function TX509Cert.TryParseDer(const Der: string; out Cert: TX509Cert): Boolean;
var
  p, endIdx, certEnd, tbsPos, tbsEnd, verPos, verEnd, valPos, valEnd, extSeqPos: Integer;
  tag, innerTag: Byte;
  vs, vl, rs, rl: Integer;
  tbsAlg, outerAlg: TTlsCertSigAlg;
  c: TX509Cert;
begin
  Result := false;
  Cert := nil;
  p := 1;
  endIdx := Length(Der);
  if not DerReadTLV(Der, p, endIdx, tag, vs, vl, rs, rl) or (tag <> $30) or (p <= endIdx) then
    exit;
  certEnd := vs + vl - 1;
  p := vs;

  c := TX509Cert.Create;
  try
    c.RawDer := Der;
    c.Version := 1;

    { 1. TBSCertificate }
    if not DerReadTLV(Der, p, certEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    begin
      c.Free;
      exit;
    end;
    c.TbsDer := Copy(Der, rs, rl);
    tbsPos := vs;
    tbsEnd := vs + vl - 1;

    { Optional [0] EXPLICIT Version }
    if (tbsPos <= tbsEnd) and (Ord(Der[tbsPos]) = $A0) then
    begin
      if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) then
      begin
        c.Free;
        exit;
      end;
      verPos := vs;
      verEnd := vs + vl - 1;
      if not DerReadSmallInt(Der, verPos, verEnd, c.Version) then
      begin
        c.Free;
        exit;
      end;
      Inc(c.Version); { 0->v1, 1->v2, 2->v3 }
    end;

    { serialNumber INTEGER (some old roots encode negative serials; read raw INTEGER TLV) }
    if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) or (tag <> $02) or (vl < 1) then
    begin
      c.Free;
      exit;
    end;
    c.SerialNumber := Copy(Der, vs, vl);

    { signature AlgorithmIdentifier }
    if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    begin
      c.Free;
      exit;
    end;
    if not ParseSigAlgId(Der, vs, vs + vl - 1, tbsAlg) then
      tbsAlg := csaUnknown;

    { issuer Name }
    if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    begin
      c.Free;
      exit;
    end;
    c.IssuerDer := Copy(Der, rs, rl);
    c.IssuerCN := ExtractCommonName(c.IssuerDer);

    { validity SEQUENCE (notBefore, notAfter) }
    if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    begin
      c.Free;
      exit;
    end;
    valPos := vs;
    valEnd := vs + vl - 1;
    if not DerReadTLV(Der, valPos, valEnd, innerTag, vs, vl, rs, rl) or
       not ParseAsn1Time(innerTag, Copy(Der, vs, vl), c.NotBefore) then
    begin
      c.Free;
      exit;
    end;
    if not DerReadTLV(Der, valPos, valEnd, innerTag, vs, vl, rs, rl) or
       not ParseAsn1Time(innerTag, Copy(Der, vs, vl), c.NotAfter) then
    begin
      c.Free;
      exit;
    end;

    { subject Name }
    if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    begin
      c.Free;
      exit;
    end;
    c.SubjectDer := Copy(Der, rs, rl);
    c.SubjectCN := ExtractCommonName(c.SubjectDer);

    { subjectPublicKeyInfo }
    if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) or (tag <> $30) or
       not ParseSpki(Der, vs, vs + vl - 1, c) then
    begin
      c.Free;
      exit;
    end;

    { Optional issuerUniqueID [1], subjectUniqueID [2], extensions [3] }
    while tbsPos <= tbsEnd do
    begin
      if not DerReadTLV(Der, tbsPos, tbsEnd, tag, vs, vl, rs, rl) then
      begin
        c.Free;
        exit;
      end;
      if tag = $A3 then
      begin
        extSeqPos := vs;
        if not DerReadTLV(Der, extSeqPos, vs + vl - 1, innerTag, valPos, valEnd, rs, rl) or
           (innerTag <> $30) or
           not ParseX509Extensions(Der, valPos, valPos + valEnd - 1, c) then
        begin
          c.Free;
          exit;
        end;
      end;
    end;

    { 2. signatureAlgorithm }
    if not DerReadTLV(Der, p, certEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    begin
      c.Free;
      exit;
    end;
    if not ParseSigAlgId(Der, vs, vs + vl - 1, outerAlg) then
      outerAlg := csaUnknown;
    if (tbsAlg <> outerAlg) then
      c.SigAlg := csaUnknown
    else
      c.SigAlg := outerAlg;

    { 3. signatureValue BIT STRING }
    if not DerReadTLV(Der, p, certEnd, tag, vs, vl, rs, rl) or
       (tag <> $03) or (vl < 2) or (Ord(Der[vs]) <> 0) or (p <= certEnd) then
    begin
      c.Free;
      exit;
    end;
    c.SigValue := Copy(Der, vs + 1, vl - 1);

    Cert := c;
    Result := true;
  except
    c.Free;
    raise;
  end;
end;

class function TX509Cert.ParseDer(const Der: string): TX509Cert;
var
  c: TX509Cert;
begin
  if not TryParseDer(Der, c) then
    raise ETlsError.Create('nettls: invalid X.509 certificate DER');
  Result := c;
end;

class function TX509Cert.ParsePemChain(const Pem: string): TX509CertArray;
var
  blocks: TPemBlockArray;
  i, count: Integer;
  c: TX509Cert;
begin
  Result := nil;
  count := 0;
  blocks := PemDecodeBlocks(Pem);
  for i := 0 to High(blocks) do
    if blocks[i].LabelName = 'CERTIFICATE' then
    begin
      c := ParseDer(blocks[i].Der);
      SetLength(Result, count + 1);
      Result[count] := c;
      Inc(count);
    end;
end;

function TX509Cert.VerifySignedBy(Issuer: TX509Cert): Boolean;
begin
  Result := false;
  if (Issuer = nil) or (Issuer.SubjectDer <> IssuerDer) then
    exit;
  case SigAlg of
    csaEd25519:
      if Issuer.KeyKind = tkEd25519 then
        Result := Ed25519Verify(Issuer.PublicKey, TbsDer, SigValue);
    csaEcdsaSha256:
      if Issuer.KeyKind = tkEcP256 then
        Result := EcdsaP256Verify(Issuer.PublicKey, HashBytes(haSha256, TbsDer), SigValue);
    csaEcdsaSha384:
      if Issuer.KeyKind = tkEcP384 then
        Result := EcdsaP384Verify(Issuer.PublicKey, HashBytes(haSha384, TbsDer), SigValue);
    csaRsaPkcs1Sha256:
      if Issuer.KeyKind = tkRsa then
        Result := RsaVerifyPkcs1(haSha256, Issuer.PublicKey, Issuer.RsaExponent, TbsDer, SigValue);
    csaRsaPkcs1Sha384:
      if Issuer.KeyKind = tkRsa then
        Result := RsaVerifyPkcs1(haSha384, Issuer.PublicKey, Issuer.RsaExponent, TbsDer, SigValue);
    csaRsaPkcs1Sha512:
      if Issuer.KeyKind = tkRsa then
        Result := RsaVerifyPkcs1(haSha512, Issuer.PublicKey, Issuer.RsaExponent, TbsDer, SigValue);
    csaRsaPssSha256:
      if Issuer.KeyKind = tkRsa then
        Result := RsaVerifyPss(haSha256, Issuer.PublicKey, Issuer.RsaExponent, TbsDer, SigValue, -1);
    csaRsaPssSha384:
      if Issuer.KeyKind = tkRsa then
        Result := RsaVerifyPss(haSha384, Issuer.PublicKey, Issuer.RsaExponent, TbsDer, SigValue, -1);
    csaRsaPssSha512:
      if Issuer.KeyKind = tkRsa then
        Result := RsaVerifyPss(haSha512, Issuer.PublicKey, Issuer.RsaExponent, TbsDer, SigValue, -1);
  end;
end;

function IsIpv4Literal(const Host: string; out Normalized: string): Boolean;
var
  i, n, partVal, partDigits, dots: Integer;
  octs: array[0..3] of Integer;
  ch: AnsiChar;
begin
  Result := false;
  Normalized := '';
  n := Length(Host);
  if (n < 7) or (n > 15) then
    exit;
  dots := 0;
  partVal := 0;
  partDigits := 0;
  for i := 1 to n do
  begin
    invariant (dots >= 0) and (dots <= 3);
    invariant (partVal >= 0) and (partVal <= 255) and (partDigits >= 0) and (partDigits < i);
    ch := Host[i];
    if ch = '.' then
    begin
      if (partDigits = 0) or (dots >= 3) then
        exit;
      octs[dots] := partVal;
      Inc(dots);
      partVal := 0;
      partDigits := 0;
    end
    else if (ch >= '0') and (ch <= '9') then
    begin
      if (partDigits > 0) and (partVal = 0) then
        exit; { reject leading zeros }
      partVal := partVal * 10 + (Ord(ch) - Ord('0'));
      Inc(partDigits);
      if partVal > 255 then
        exit;
    end
    else
      exit;
  end;
  if (dots <> 3) or (partDigits = 0) then
    exit;
  octs[3] := partVal;
  Normalized := IntToStr(octs[0]) + '.' + IntToStr(octs[1]) + '.' +
                IntToStr(octs[2]) + '.' + IntToStr(octs[3]);
  Result := true;
end;

function ParseIpv4Bytes(const S: string; out Raw4: string): Boolean;
var
  norm, part: string;
  i, p: Integer;
  octs: array[0..3] of Byte;
begin
  Result := false;
  Raw4 := '';
  if not IsIpv4Literal(S, norm) then
    exit;
  for i := 0 to 2 do
  begin
    p := Pos('.', norm);
    part := Copy(norm, 1, p - 1);
    octs[i] := Byte(StrToInt(part));
    Delete(norm, 1, p);
  end;
  octs[3] := Byte(StrToInt(norm));
  SetLength(Raw4, 4);
  Raw4[1] := Chr(octs[0]);
  Raw4[2] := Chr(octs[1]);
  Raw4[3] := Chr(octs[2]);
  Raw4[4] := Chr(octs[3]);
  Result := true;
end;

function MatchDnsPattern(const Pattern, Host: string): Boolean;
var
  pat, h, suffix, prefix: string;
begin
  pat := LowerCase(Pattern);
  h := LowerCase(Host);
  if (Length(pat) > 0) and (pat[Length(pat)] = '.') then
    SetLength(pat, Length(pat) - 1);
  if (Length(h) > 0) and (h[Length(h)] = '.') then
    SetLength(h, Length(h) - 1);
  if (pat = '') or (h = '') then
    exit(false);
  if pat = h then
    exit(true);
  { RFC 6125 section 6.4.3: leftmost label '*' only ('*.example.com') }
  if (Length(pat) > 2) and (Copy(pat, 1, 2) = '*.') then
  begin
    suffix := Copy(pat, 2, MaxInt); { '.example.com' }
    { Suffix must have at least two labels (e.g. '.example.com' has another dot) }
    if Pos('.', Copy(suffix, 2, MaxInt)) = 0 then
      exit(false);
    if (Length(h) > Length(suffix)) and
       (Copy(h, Length(h) - Length(suffix) + 1, Length(suffix)) = suffix) then
    begin
      prefix := Copy(h, 1, Length(h) - Length(suffix));
      { Wildcard matches exactly one non-empty label }
      if (prefix <> '') and (Pos('.', prefix) = 0) then
        exit(true);
    end;
  end;
  Result := false;
end;

function TX509Cert.MatchesHost(const Host: string): Boolean;
var
  ipNorm: string;
  i: Integer;
begin
  Result := false;
  if Host = '' then
    exit;
  if IsIpv4Literal(Host, ipNorm) then
  begin
    for i := 0 to High(IpAddrs) do
      if IpAddrs[i] = ipNorm then
        exit(true);
    exit(false);
  end;
  if (Length(DnsNames) > 0) or (Length(IpAddrs) > 0) then
  begin
    for i := 0 to High(DnsNames) do
      if MatchDnsPattern(DnsNames[i], Host) then
        exit(true);
    exit(false);
  end;
  if SubjectCN <> '' then
    Result := MatchDnsPattern(SubjectCN, Host);
end;

{ ---- Private Key Loading & X.509 Certificate Generation ---- }

function ParseSec1EcPrivateKey(const Der: string; out Key: TTlsPrivateKey): Boolean;
var
  p, endIdx, seqEnd, ctxPos: Integer;
  tag, innerTag: Byte;
  vs, vl, rs, rl, ver: Integer;
  curveOid: string;
begin
  Result := false;
  p := 1;
  endIdx := Length(Der);
  if not DerReadTLV(Der, p, endIdx, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  seqEnd := vs + vl - 1;
  p := vs;
  if not DerReadSmallInt(Der, p, seqEnd, ver) or (ver <> 1) then
    exit;
  if not DerReadTLV(Der, p, seqEnd, tag, vs, vl, rs, rl) or (tag <> $04) or (vl <> 32) then
    exit;
  Key.Kind := tkEcP256;
  Key.PrivBytes := Copy(Der, vs, 32);
  while p <= seqEnd do
  begin
    if not DerReadTLV(Der, p, seqEnd, tag, vs, vl, rs, rl) then
      exit;
    if tag = $A0 then
    begin
      ctxPos := vs;
      if not DerReadTLV(Der, ctxPos, vs + vl - 1, innerTag, vs, vl, rs, rl) or
         (innerTag <> $06) then
        exit;
      curveOid := Copy(Der, vs, vl);
      if curveOid <> OID_SECP256R1 then
        exit;
    end;
  end;
  Key.PubBytes := P256PublicKey(Key.PrivBytes);
  Result := true;
end;

function ParsePkcs1RsaPrivateKey(const Der: string; out Key: TTlsPrivateKey): Boolean;
var
  p, endIdx, seqEnd, ver: Integer;
  tag: Byte;
  vs, vl, rs, rl: Integer;
  nBytes, eBytes, dBytes: string;
begin
  Result := false;
  p := 1;
  endIdx := Length(Der);
  if not DerReadTLV(Der, p, endIdx, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  seqEnd := vs + vl - 1;
  p := vs;
  if not DerReadSmallInt(Der, p, seqEnd, ver) then
    exit;
  if not DerReadUnsignedInt(Der, p, seqEnd, nBytes) then
    exit;
  if not DerReadUnsignedInt(Der, p, seqEnd, eBytes) then
    exit;
  if not DerReadUnsignedInt(Der, p, seqEnd, dBytes) then
    exit;
  { Pad dBytes to modulus length if needed }
  while Length(dBytes) < Length(nBytes) do
    dBytes := #0 + dBytes;
  Key.Kind := tkRsa;
  Key.PubBytes := nBytes;
  Key.RsaExp := eBytes;
  Key.PrivBytes := dBytes;
  Result := true;
end;

function ParsePkcs8PrivateKey(const Der: string; out Key: TTlsPrivateKey): Boolean;
var
  p, endIdx, seqEnd, algPos, algEnd, innerPos: Integer;
  tag: Byte;
  vs, vl, rs, rl, ver: Integer;
  oid, curveOid, pkOctets: string;
begin
  Result := false;
  p := 1;
  endIdx := Length(Der);
  if not DerReadTLV(Der, p, endIdx, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  seqEnd := vs + vl - 1;
  p := vs;
  if not DerReadSmallInt(Der, p, seqEnd, ver) then
    exit;
  if not DerReadTLV(Der, p, seqEnd, tag, vs, vl, rs, rl) or (tag <> $30) then
    exit;
  algPos := vs;
  algEnd := vs + vl - 1;
  if not DerReadTLV(Der, algPos, algEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
    exit;
  oid := Copy(Der, vs, vl);
  curveOid := '';
  if oid = OID_EC_PUBLIC_KEY then
  begin
    if not DerReadTLV(Der, algPos, algEnd, tag, vs, vl, rs, rl) or (tag <> $06) then
      exit;
    curveOid := Copy(Der, vs, vl);
  end;
  if not DerReadTLV(Der, p, seqEnd, tag, vs, vl, rs, rl) or (tag <> $04) then
    exit;
  pkOctets := Copy(Der, vs, vl);

  if oid = OID_ED25519 then
  begin
    innerPos := 1;
    if not DerReadTLV(pkOctets, innerPos, Length(pkOctets), tag, vs, vl, rs, rl) or
       (tag <> $04) or (vl <> 32) then
      exit;
    Key.Kind := tkEd25519;
    Key.PrivBytes := Copy(pkOctets, vs, 32);
    Key.PubBytes := Ed25519PublicKey(Key.PrivBytes);
    Result := true;
  end
  else if (oid = OID_EC_PUBLIC_KEY) and (curveOid = OID_SECP256R1) then
    Result := ParseSec1EcPrivateKey(pkOctets, Key)
  else if oid = OID_RSA_ENCRYPTION then
    Result := ParsePkcs1RsaPrivateKey(pkOctets, Key);
end;

function TlsLoadPrivateKeyPem(const Pem: string): TTlsPrivateKey;
var
  blocks: TPemBlockArray;
  i: Integer;
  k: TTlsPrivateKey;
begin
  FillChar(k, SizeOf(k), 0);
  k.Kind := tkNone;
  blocks := PemDecodeBlocks(Pem);
  for i := 0 to High(blocks) do
  begin
    if (blocks[i].LabelName = 'PRIVATE KEY') and ParsePkcs8PrivateKey(blocks[i].Der, k) then
    begin
      Result := k;
      exit;
    end;
    if (blocks[i].LabelName = 'EC PRIVATE KEY') and ParseSec1EcPrivateKey(blocks[i].Der, k) then
    begin
      Result := k;
      exit;
    end;
    if (blocks[i].LabelName = 'RSA PRIVATE KEY') and ParsePkcs1RsaPrivateKey(blocks[i].Der, k) then
    begin
      Result := k;
      exit;
    end;
  end;
  Result := k;
  raise ETlsError.Create('nettls: no supported private key (Ed25519, P-256, RSA) in PEM');
end;

function GenerateRandomP256Scalar: string;
var
  s: string;
  allZero: Boolean;
  i: Integer;
begin
  { Rejection-sample 32 random bytes strictly in 1..2^255-1 (< n for P-256) }
  while true do
  begin
    s := RandomBytes(32);
    s[1] := Chr(Ord(s[1]) and $7F);
    allZero := true;
    for i := 1 to 32 do
      if s[i] <> #0 then
        allZero := false;
    if not allZero then
      exit(s);
  end;
end;

function EncodePrivateKeyPkcs8Pem(const Key: TTlsPrivateKey): string;
var
  algId, innerKey, pkcs8: string;
begin
  case Key.Kind of
    tkEd25519:
      begin
        algId := DerWrap($30, DerOid(OID_ED25519));
        innerKey := DerOctetString(Key.PrivBytes);
      end;
    tkEcP256:
      begin
        algId := DerWrap($30, DerOid(OID_EC_PUBLIC_KEY) + DerOid(OID_SECP256R1));
        innerKey := DerWrap($30,
          DerSmallInt(1) +
          DerOctetString(Key.PrivBytes) +
          DerWrap($A1, DerBitString(Key.PubBytes)));
      end;
  else
    raise ETlsError.Create('nettls: unsupported key kind for PKCS#8 generation');
  end;
  pkcs8 := DerWrap($30, DerSmallInt(0) + algId + DerOctetString(innerKey));
  Result := PemEncodeBlock('PRIVATE KEY', pkcs8);
end;

function BuildDistinguishedName(const CommonName: string): string;
var
  atv, rdn: string;
begin
  atv := DerWrap($30, DerOid(OID_COMMON_NAME) + DerUtf8String(CommonName));
  rdn := DerWrap($31, atv);
  Result := DerWrap($30, rdn);
end;

function BuildSpkiDer(const Key: TTlsPrivateKey): string;
begin
  case Key.Kind of
    tkEd25519:
      Result := DerWrap($30,
        DerWrap($30, DerOid(OID_ED25519)) +
        DerBitString(Key.PubBytes));
    tkEcP256:
      Result := DerWrap($30,
        DerWrap($30, DerOid(OID_EC_PUBLIC_KEY) + DerOid(OID_SECP256R1)) +
        DerBitString(Key.PubBytes));
  else
    raise ETlsError.Create('nettls: unsupported key kind for SPKI generation');
  end;
end;

function BuildCertDer(const CommonName: string;
                      const DnsNames, IpAddrs: array of string;
                      IsCA: Boolean; PathLen: Integer;
                      const SubjectKey: TTlsPrivateKey;
                      const IssuerNameDer: string;
                      const IssuerKey: TTlsPrivateKey;
                      NotBeforeUnix, NotAfterUnix: Int64): string;
var
  serial, sigAlgId, subjectDer, validity, spki, exts, bcInner, sanInner, raw4: string;
  kuByte: Byte;
  tbs, sig, certDer: string;
  i: Integer;
begin
  serial := RandomBytes(16);
  serial[1] := Chr((Ord(serial[1]) and $7F) or $01);

  case IssuerKey.Kind of
    tkEd25519:
      sigAlgId := DerWrap($30, DerOid(OID_ED25519));
    tkEcP256:
      sigAlgId := DerWrap($30, DerOid(OID_ECDSA_WITH_SHA256));
  else
    raise ETlsError.Create('nettls: unsupported issuer key kind for cert signing');
  end;

  subjectDer := BuildDistinguishedName(CommonName);
  validity := DerWrap($30, DerEncodeTime(NotBeforeUnix) + DerEncodeTime(NotAfterUnix));
  spki := BuildSpkiDer(SubjectKey);

  exts := '';
  { BasicConstraints (critical for CA) }
  if IsCA then
  begin
    bcInner := DerBoolean(true);
    if PathLen >= 0 then
      bcInner := bcInner + DerSmallInt(PathLen);
    exts := exts + DerWrap($30,
      DerOid(OID_EXT_BASIC_CONSTRAINTS) +
      DerBoolean(true) +
      DerOctetString(DerWrap($30, bcInner)));
    { KeyUsage: digitalSignature ($80) | keyCertSign ($04) | cRLSign ($02) = $86, 1 unused bit }
    kuByte := $86;
    exts := exts + DerWrap($30,
      DerOid(OID_EXT_KEY_USAGE) +
      DerBoolean(true) +
      DerOctetString(DerBitString(Chr(kuByte), 1)));
  end
  else
  begin
    exts := exts + DerWrap($30,
      DerOid(OID_EXT_BASIC_CONSTRAINTS) +
      DerOctetString(DerWrap($30, '')));
    { KeyUsage: digitalSignature ($80), 7 unused bits }
    kuByte := $80;
    exts := exts + DerWrap($30,
      DerOid(OID_EXT_KEY_USAGE) +
      DerBoolean(true) +
      DerOctetString(DerBitString(Chr(kuByte), 7)));
    { ExtendedKeyUsage: id-kp-serverAuth }
    exts := exts + DerWrap($30,
      DerOid(OID_EXT_EKU) +
      DerOctetString(DerWrap($30, DerOid(OID_KP_SERVER_AUTH))));
  end;

  { SubjectAltName }
  sanInner := '';
  for i := 0 to High(DnsNames) do
    if DnsNames[i] <> '' then
      sanInner := sanInner + DerWrap($82, DnsNames[i]);
  for i := 0 to High(IpAddrs) do
    if ParseIpv4Bytes(IpAddrs[i], raw4) then
      sanInner := sanInner + DerWrap($87, raw4);
  if sanInner <> '' then
    exts := exts + DerWrap($30,
      DerOid(OID_EXT_SAN) +
      DerOctetString(DerWrap($30, sanInner)));

  tbs := DerWrap($30,
    DerWrap($A0, DerSmallInt(2)) +
    DerIntBytes(serial) +
    sigAlgId +
    IssuerNameDer +
    validity +
    subjectDer +
    spki +
    DerWrap($A3, DerWrap($30, exts)));

  case IssuerKey.Kind of
    tkEd25519:
      sig := Ed25519Sign(IssuerKey.PrivBytes, tbs);
    tkEcP256:
      sig := EcdsaP256Sign(IssuerKey.PrivBytes, HashBytes(haSha256, tbs));
  end;

  certDer := DerWrap($30, tbs + sigAlgId + DerBitString(sig, 0));
  Result := certDer;
end;

procedure GenerateNewKeyPair(KeyKind: TTlsKeyKind; out Key: TTlsPrivateKey);
begin
  FillChar(Key, SizeOf(Key), 0);
  Key.Kind := KeyKind;
  case KeyKind of
    tkEd25519:
      begin
        Key.PrivBytes := RandomBytes(32);
        Key.PubBytes := Ed25519PublicKey(Key.PrivBytes);
      end;
    tkEcP256:
      begin
        Key.PrivBytes := GenerateRandomP256Scalar;
        Key.PubBytes := P256PublicKey(Key.PrivBytes);
      end;
  else
    raise ETlsError.Create('nettls: cert generator supports tkEcP256 and tkEd25519');
  end;
end;

procedure TlsMakeSelfSignedCert(const CommonName: string;
  const DnsNames, IpAddrs: array of string;
  out CertPem, KeyPem: string;
  KeyKind: TTlsKeyKind;
  ValidDays: Integer);
var
  key: TTlsPrivateKey;
  nowSec: Int64;
  dn, der: string;
begin
  GenerateNewKeyPair(KeyKind, key);
  nowSec := TlsUnixNow;
  dn := BuildDistinguishedName(CommonName);
  der := BuildCertDer(CommonName, DnsNames, IpAddrs, true, -1, key, dn, key,
                      nowSec - 3600, nowSec + Int64(ValidDays) * 86400);
  CertPem := PemEncodeBlock('CERTIFICATE', der);
  KeyPem := EncodePrivateKeyPkcs8Pem(key);
end;

procedure TlsMakeSignedCert(const CommonName: string;
  const DnsNames, IpAddrs: array of string;
  IsCA: Boolean; PathLen: Integer;
  const IssuerCertPem, IssuerKeyPem: string;
  out CertPem, KeyPem: string;
  KeyKind: TTlsKeyKind;
  ValidBeforeSec: Int64;
  ValidAfterSec: Int64);
var
  issuers: TX509CertArray;
  issuerKey, subjKey: TTlsPrivateKey;
  nowSec, i: Int64;
  der: string;
begin
  issuers := TX509Cert.ParsePemChain(IssuerCertPem);
  if Length(issuers) = 0 then
    raise ETlsError.Create('nettls: issuer certificate PEM is empty');
  try
    issuerKey := TlsLoadPrivateKeyPem(IssuerKeyPem);
    GenerateNewKeyPair(KeyKind, subjKey);
    nowSec := TlsUnixNow;
    der := BuildCertDer(CommonName, DnsNames, IpAddrs, IsCA, PathLen,
                        subjKey, issuers[0].SubjectDer, issuerKey,
                        nowSec + ValidBeforeSec, nowSec + ValidAfterSec);
    CertPem := PemEncodeBlock('CERTIFICATE', der);
    KeyPem := EncodePrivateKeyPkcs8Pem(subjKey);
  finally
    for i := 0 to High(issuers) do
      issuers[i].Free;
  end;
end;

{ ---- TTlsRootStore & TlsSystemRoots ---- }

function HashNameDer(const S: string): Cardinal;
var
  i: Integer;
  h: Cardinal;
begin
  h := 2166136261;
  for i := 1 to Length(S) do
    h := Cardinal((QWord(h xor Cardinal(Ord(S[i]))) * QWord(16777619)) and QWord($FFFFFFFF));
  if h = 0 then
    h := 1;
  Result := h;
end;

constructor TTlsRootStore.Create;
begin
  inherited Create;
  SetLength(FBuckets, 64);
end;

destructor TTlsRootStore.Destroy;
var
  i: Integer;
begin
  for i := 0 to High(FCerts) do
    FCerts[i].Free;
  inherited Destroy;
end;

procedure TTlsRootStore.IndexCert(Idx: Integer);
var
  h, mask, slot: Cardinal;
  n: Integer;
begin
  h := HashNameDer(FCerts[Idx].SubjectDer);
  mask := Cardinal(Length(FBuckets) - 1);
  slot := h and mask;
  while (FBuckets[slot].Hash <> 0) and (FBuckets[slot].Hash <> h) do
    slot := (slot + 1) and mask;
  FBuckets[slot].Hash := h;
  n := Length(FBuckets[slot].Indices);
  SetLength(FBuckets[slot].Indices, n + 1);
  FBuckets[slot].Indices[n] := Idx;
end;

procedure TTlsRootStore.RebuildIndex;
var
  newCap, i: Integer;
begin
  newCap := 64;
  while newCap < Length(FCerts) * 2 do
    newCap := newCap * 2;
  FBuckets := nil;
  SetLength(FBuckets, newCap);
  for i := 0 to High(FCerts) do
    IndexCert(i);
end;

procedure TTlsRootStore.AddCert(Cert: TX509Cert);
var
  n: Integer;
begin
  if Cert = nil then
    exit;
  n := Length(FCerts);
  SetLength(FCerts, n + 1);
  FCerts[n] := Cert;
  if (n + 1) * 2 >= Length(FBuckets) then
    RebuildIndex
  else
    IndexCert(n);
end;

function TTlsRootStore.AddCertDer(const Der: string): Boolean;
var
  c: TX509Cert;
begin
  Result := TX509Cert.TryParseDer(Der, c);
  if Result then
    AddCert(c);
end;

function TTlsRootStore.LoadPem(const Pem: string): Integer;
var
  blocks: TPemBlockArray;
  i: Integer;
begin
  Result := 0;
  blocks := PemDecodeBlocks(Pem);
  for i := 0 to High(blocks) do
    if (blocks[i].LabelName = 'CERTIFICATE') and AddCertDer(blocks[i].Der) then
      Inc(Result);
end;

function TTlsRootStore.LoadFile(const Path: string): Integer;
var
  pem: string;
begin
  if not ReadWholeFile(Path, pem) then
    exit(0);
  Result := LoadPem(pem);
end;

function TTlsRootStore.Count: Integer;
begin
  Result := Length(FCerts);
end;

function TTlsRootStore.GetCert(Idx: Integer): TX509Cert;
  requires (Idx >= 0) and (Idx < Length(FCerts));
begin
  Result := FCerts[Idx];
end;

function TTlsRootStore.VerifyChain(const Chain: array of TX509Cert;
                                   const HostName: string;
                                   NowUnix: Int64;
                                   out ErrMsg: string): Boolean;
var
  nowSec: Int64;
  cur, root, cand, nextCert: TX509Cert;
  used: array of Boolean;
  depth, intermediatesBelow, i, nextIdx: Integer;
  h, mask, slot: Cardinal;
begin
  Result := false;
  ErrMsg := '';
  if Length(Chain) = 0 then
  begin
    ErrMsg := 'peer sent an empty certificate chain';
    exit;
  end;
  if NowUnix <> 0 then
    nowSec := NowUnix
  else
    nowSec := TlsUnixNow;

  cur := Chain[0];
  if (nowSec < cur.NotBefore) or (nowSec > cur.NotAfter) then
  begin
    ErrMsg := 'server certificate is expired or not yet valid';
    exit;
  end;
  if (HostName <> '') and not cur.MatchesHost(HostName) then
  begin
    ErrMsg := 'certificate does not match host "' + HostName + '"';
    exit;
  end;
  if cur.HasKeyUsage and ((cur.KeyUsageBits and TLS_KU_DIGITAL_SIGNATURE) = 0) then
  begin
    ErrMsg := 'leaf certificate KeyUsage forbids digitalSignature';
    exit;
  end;
  if cur.HasAnyEku and not cur.HasServerAuthEku then
  begin
    ErrMsg := 'leaf certificate ExtendedKeyUsage excludes serverAuth';
    exit;
  end;

  SetLength(used, Length(Chain));
  used[0] := true;
  intermediatesBelow := 0;
  mask := Cardinal(Length(FBuckets) - 1);

  for depth := 0 to 8 do
  begin
    { 1. Check trusted roots matching cur.IssuerDer }
    if Length(FCerts) > 0 then
    begin
      h := HashNameDer(cur.IssuerDer);
      slot := h and mask;
      while FBuckets[slot].Hash <> 0 do
      begin
        if FBuckets[slot].Hash = h then
        begin
          for i := 0 to High(FBuckets[slot].Indices) do
          begin
            root := FCerts[FBuckets[slot].Indices[i]];
            if (root.SubjectDer = cur.IssuerDer) and
               (nowSec >= root.NotBefore) and (nowSec <= root.NotAfter) and
               (not root.HasBasicConstraints or root.IsCA) and
               (not root.HasKeyUsage or ((root.KeyUsageBits and TLS_KU_KEY_CERT_SIGN) <> 0)) then
            begin
              if (root.RawDer = cur.RawDer) or cur.VerifySignedBy(root) then
                exit(true);
            end;
          end;
          break;
        end;
        slot := (slot + 1) and mask;
      end;
    end;

    { 2. Step to an intermediate CA in the peer's presented chain }
    nextCert := nil;
    nextIdx := -1;
    for i := 1 to High(Chain) do
      if not used[i] and (Chain[i].SubjectDer = cur.IssuerDer) then
      begin
        cand := Chain[i];
        if (nowSec >= cand.NotBefore) and (nowSec <= cand.NotAfter) and
           cand.HasBasicConstraints and cand.IsCA and
           (not cand.HasKeyUsage or ((cand.KeyUsageBits and TLS_KU_KEY_CERT_SIGN) <> 0)) and
           (not cand.HasPathLen or (intermediatesBelow <= cand.PathLen)) and
           cur.VerifySignedBy(cand) then
        begin
          nextCert := cand;
          nextIdx := i;
          break;
        end;
      end;

    if nextCert = nil then
    begin
      ErrMsg := 'certificate chain is not signed by any trusted root CA';
      exit;
    end;
    used[nextIdx] := true;
    if nextCert.SubjectDer <> nextCert.IssuerDer then
      Inc(intermediatesBelow);
    cur := nextCert;
  end;
  ErrMsg := 'certificate chain exceeds maximum depth';
end;

var
  GSystemRoots: TTlsRootStore;
  GSystemRootsMutex: Pointer;

function LoadSystemRootStore: TTlsRootStore;
{$IFNDEF MSWINDOWS}
const
  PosixBundles: array[0..5] of string = (
    '/etc/ssl/certs/ca-certificates.crt',
    '/etc/pki/tls/certs/ca-bundle.crt',
    '/etc/ssl/ca-bundle.pem',
    '/etc/ssl/cert.pem',
    '/usr/local/etc/openssl/cert.pem',
    '/etc/openssl/cert.pem'
  );
var
  i: Integer;
{$ELSE}
var
  hStore: Pointer;
  ctx: PCertContext;
  der: string;
{$ENDIF}
  envFile: string;
begin
  Result := TTlsRootStore.Create;
  envFile := GetEnvironmentVariable('SSL_CERT_FILE');
  if (envFile <> '') and (Result.LoadFile(envFile) > 0) then
    exit;
{$IFDEF MSWINDOWS}
  unsafe
  hStore := CertOpenSystemStoreA(0, 'ROOT');
  if hStore <> nil then
  begin
    ctx := CertEnumCertificatesInStore(hStore, nil);
    while ctx <> nil do
    begin
      if (ctx^.dwCertEncodingType and 1) <> 0 then
      begin
        SetLength(der, Integer(ctx^.cbCertEncoded));
        if ctx^.cbCertEncoded > 0 then
          Move(PAnsiChar(ctx^.pbCertEncoded)^, der[1], Integer(ctx^.cbCertEncoded));
        Result.AddCertDer(der);
      end;
      ctx := CertEnumCertificatesInStore(hStore, ctx);
    end;
    CertCloseStore(hStore, 0);
  end;
  end;
{$ELSE}
  for i := 0 to High(PosixBundles) do
    if Result.LoadFile(PosixBundles[i]) > 0 then
      exit;
{$ENDIF}
end;

function TlsSystemRoots: TTlsRootStore;
begin
  if GSystemRoots <> nil then
    exit(GSystemRoots);
  unsafe
    pas_mutex_lock(GSystemRootsMutex);
    try
      if GSystemRoots = nil then
        GSystemRoots := LoadSystemRootStore;
      Result := GSystemRoots;
    finally
      pas_mutex_unlock(GSystemRootsMutex);
    end
  end;
end;

{ ---- TTlsServerConfig ---- }

procedure TTlsServerConfig.ClearCerts;
var
  i: Integer;
begin
  for i := 0 to High(FCerts) do
    FCerts[i].Free;
  FCerts := nil;
end;

destructor TTlsServerConfig.Destroy;
begin
  ClearCerts;
  inherited Destroy;
end;

procedure TTlsServerConfig.LoadPem(const CertChainPem, KeyPem: string);
begin
  ClearCerts;
  FCerts := TX509Cert.ParsePemChain(CertChainPem);
  if Length(FCerts) = 0 then
    raise ETlsError.Create('nettls: server certificate PEM contains no CERTIFICATE blocks');
  FPrivKey := TlsLoadPrivateKeyPem(KeyPem);
  if FCerts[0].KeyKind <> FPrivKey.Kind then
    raise ETlsError.Create('nettls: server private key kind does not match leaf certificate');
  if FCerts[0].PublicKey <> FPrivKey.PubBytes then
    raise ETlsError.Create('nettls: server private key does not match leaf certificate public key');
end;

procedure TTlsServerConfig.LoadFiles(const CertChainPath, KeyPath: string);
var
  certPem, keyPem: string;
begin
  if not ReadWholeFile(CertChainPath, certPem) then
    raise ETlsError.Create('nettls: cannot read certificate file: ' + CertChainPath);
  if not ReadWholeFile(KeyPath, keyPem) then
    raise ETlsError.Create('nettls: cannot read private key file: ' + KeyPath);
  LoadPem(certPem, keyPem);
end;

function TTlsServerConfig.CertCount: Integer;
begin
  Result := Length(FCerts);
end;

function TTlsServerConfig.GetCert(Idx: Integer): TX509Cert;
  requires (Idx >= 0) and (Idx < Length(FCerts));
begin
  Result := FCerts[Idx];
end;

{ ---- TLS 1.3 Key Schedule (RFC 8446 Section 7) ---- }

const
  TLS_HRR_RANDOM =
    #$CF#$21#$AD#$74#$E5#$9A#$61#$11#$BE#$1D#$8C#$02#$1E#$65#$B8#$91 +
    #$C2#$A2#$11#$16#$7A#$BB#$8C#$5E#$07#$9E#$09#$E2#$C8#$A8#$33#$9C;

  TLS_MAX_PLAINTEXT  = 16384;
  TLS_MAX_CIPHERTEXT = 16384 + 256;

  TLS_CT_CHANGE_CIPHER_SPEC = 20;
  TLS_CT_ALERT              = 21;
  TLS_CT_HANDSHAKE          = 22;
  TLS_CT_APPLICATION_DATA   = 23;

  TLS_HS_CLIENT_HELLO         = 1;
  TLS_HS_SERVER_HELLO         = 2;
  TLS_HS_NEW_SESSION_TICKET   = 4;
  TLS_HS_ENCRYPTED_EXTENSIONS = 8;
  TLS_HS_CERTIFICATE          = 11;
  TLS_HS_CERTIFICATE_VERIFY   = 15;
  TLS_HS_FINISHED             = 20;
  TLS_HS_KEY_UPDATE           = 24;
  TLS_HS_MESSAGE_HASH         = 254;

  TLS_ALERT_CLOSE_NOTIFY            = 0;
  TLS_ALERT_UNEXPECTED_MESSAGE      = 10;
  TLS_ALERT_BAD_RECORD_MAC          = 20;
  TLS_ALERT_RECORD_OVERFLOW         = 22;
  TLS_ALERT_HANDSHAKE_FAILURE       = 40;
  TLS_ALERT_BAD_CERTIFICATE         = 42;
  TLS_ALERT_CERTIFICATE_EXPIRED     = 45;
  TLS_ALERT_ILLEGAL_PARAMETER       = 47;
  TLS_ALERT_UNKNOWN_CA              = 48;
  TLS_ALERT_DECODE_ERROR            = 50;
  TLS_ALERT_DECRYPT_ERROR           = 51;
  TLS_ALERT_PROTOCOL_VERSION        = 70;
  TLS_ALERT_USER_CANCELED           = 90;
  TLS_ALERT_MISSING_EXTENSION       = 109;
  TLS_ALERT_UNRECOGNIZED_NAME       = 112;
  TLS_ALERT_NO_APPLICATION_PROTOCOL = 120;

function TlsHkdfExpandLabel(Alg: THashAlg; const Secret, LabelStr, Context: string;
                            Len: Integer): string;
  requires (Length(LabelStr) <= 249) and (Length(Context) <= 255);
var
  fullLabel, info: string;
begin
  fullLabel := 'tls13 ' + LabelStr;
  info := PutU16(Word(Len)) +
          Chr(Length(fullLabel)) + fullLabel +
          Chr(Length(Context)) + Context;
  Result := HkdfExpand(Alg, Secret, info, Len);
end;

function TlsDeriveSecret(Alg: THashAlg; const Secret, LabelStr, TranscriptHash: string): string;
  requires (Length(LabelStr) <= 249) and (Length(TranscriptHash) <= 255);
begin
  Result := TlsHkdfExpandLabel(Alg, Secret, LabelStr, TranscriptHash, HashSize(Alg));
end;

function MakeRecordNonce(const Iv12: string; Seq: QWord): string;
  requires Length(Iv12) = 12;
  ensures Length(Result) = 12;
  modifies nothing;
var
  i: Integer;
  b: Byte;
begin
  Result := Iv12;
  for i := 0 to 7 do
  begin
    invariant Length(Result) = 12;
    b := Byte((Seq shr ((7 - i) * 8)) and $FF);
    Result[5 + i] := Chr((Ord(Result[5 + i]) xor b) and $FF);
  end;
end;

{ ---- TTlsEngine ---- }

constructor TTlsEngine.CreateClient(const ServerName: string; Config: TTlsClientConfig);
begin
  inherited Create;
  FRole := trClient;
  FState := tsClientStart;
  FServerName := ServerName;
  FClientCfg := Config;
end;

constructor TTlsEngine.CreateServer(Config: TTlsServerConfig);
begin
  inherited Create;
  if (Config = nil) or (Config.CertCount = 0) then
    raise ETlsError.Create('nettls: TTlsServerConfig has no certificate loaded');
  FRole := trServer;
  FState := tsServerWaitClientHello;
  FServerCfg := Config;
end;

destructor TTlsEngine.Destroy;
begin
  ClearPeerChain;
  inherited Destroy;
end;

procedure TTlsEngine.ClearPeerChain;
var
  i: Integer;
begin
  for i := 0 to High(FPeerChain) do
    FPeerChain[i].Free;
  FPeerChain := nil;
end;

function TTlsEngine.PeerCert: TX509Cert;
begin
  if Length(FPeerChain) > 0 then
    Result := FPeerChain[0]
  else
    Result := nil;
end;

function TTlsEngine.GetHandshakeDone: Boolean;
begin
  Result := FState = tsConnected;
end;

function TTlsEngine.SuiteHash(Suite: Word): THashAlg;
begin
  if Suite = TLS_AES_256_GCM_SHA384 then
    Result := haSha384
  else
    Result := haSha256;
end;

function TTlsEngine.SuiteKeyLen(Suite: Word): Integer;
begin
  if Suite = TLS_AES_128_GCM_SHA256 then
    Result := 16
  else
    Result := 32;
end;

procedure TTlsEngine.Fail(AlertDesc: Byte; const Msg: string);
begin
  if FFailed then
    exit;
  FFailed := true;
  FFailAlert := AlertDesc;
  FFailReason := Msg;
  if FState <> tsClosed then
    QueueAlert(2, AlertDesc);
  FState := tsFailed;
end;

procedure TTlsEngine.QueueRawRecord(ContentType: Byte; const Payload: string);
var
  recVersion: Word;
begin
  { RFC 8446 section 5.1: legacy_record_version is $0301 for initial ClientHello,
    $0303 for everything else }
  if (ContentType = TLS_CT_HANDSHAKE) and (FRole = trClient) and
     (FState = tsClientStart) and not FHrrDone then
    recVersion := $0301
  else
    recVersion := $0303;
  FOutBuf := FOutBuf + Chr(ContentType) + PutU16(recVersion) +
             PutU16(Word(Length(Payload))) + Payload;
end;

procedure TTlsEngine.SetupCipher(var C: TTlsTrafficCipher; Suite: Word; const Secret: string);
begin
  C.Active := true;
  C.Suite := Suite;
  C.Alg := SuiteHash(Suite);
  C.Secret := Secret;
  C.Key := TlsHkdfExpandLabel(C.Alg, Secret, 'key', '', SuiteKeyLen(Suite));
  C.Iv := TlsHkdfExpandLabel(C.Alg, Secret, 'iv', '', 12);
  C.Seq := 0;
end;

function TTlsEngine.SealRecord(var C: TTlsTrafficCipher; InnerType: Byte;
                               const Content: string): string;
var
  inner, aad, nonce, sealed: string;
  ctLen: Integer;
begin
  inner := Content + Chr(InnerType);
  ctLen := Length(inner) + 16;
  aad := Chr(TLS_CT_APPLICATION_DATA) + PutU16($0303) + PutU16(Word(ctLen));
  nonce := MakeRecordNonce(C.Iv, C.Seq);
  C.Seq := C.Seq + 1;
  if C.Suite = TLS_CHACHA20_POLY1305_SHA256 then
    sealed := ChaCha20Poly1305Seal(C.Key, nonce, aad, inner)
  else
    sealed := AesGcmSeal(C.Key, nonce, aad, inner);
  Result := aad + sealed;
end;

function TTlsEngine.OpenRecord(var C: TTlsTrafficCipher; const Header5, Ciphertext: string;
                               out InnerType: Byte; out Content: string): Boolean;
var
  nonce, plain: string;
  ok: Boolean;
  idx: Integer;
begin
  Result := false;
  InnerType := 0;
  Content := '';
  nonce := MakeRecordNonce(C.Iv, C.Seq);
  C.Seq := C.Seq + 1;
  if C.Suite = TLS_CHACHA20_POLY1305_SHA256 then
    ok := ChaCha20Poly1305Open(C.Key, nonce, Header5, Ciphertext, plain)
  else
    ok := AesGcmOpen(C.Key, nonce, Header5, Ciphertext, plain);
  if not ok then
    exit;
  idx := Length(plain);
  while (idx >= 1) and (plain[idx] = #0) do
    Dec(idx);
  if idx < 1 then
    exit;
  InnerType := Ord(plain[idx]);
  Content := Copy(plain, 1, idx - 1);
  Result := true;
end;

procedure TTlsEngine.QueueEncryptedRecord(InnerType: Byte; const Payload: string);
var
  posIdx, n, chunkLen: Integer;
begin
  n := Length(Payload);
  if n = 0 then
  begin
    FOutBuf := FOutBuf + SealRecord(FWriteCipher, InnerType, '');
    exit;
  end;
  posIdx := 1;
  while posIdx <= n do
  begin
    chunkLen := n - posIdx + 1;
    if chunkLen > TLS_MAX_PLAINTEXT then
      chunkLen := TLS_MAX_PLAINTEXT;
    FOutBuf := FOutBuf + SealRecord(FWriteCipher, InnerType, Copy(Payload, posIdx, chunkLen));
    posIdx := posIdx + chunkLen;
  end;
end;

procedure TTlsEngine.QueueAlert(Level, Desc: Byte);
var
  msg: string;
begin
  msg := Chr(Level) + Chr(Desc);
  if FWriteCipher.Active then
    QueueEncryptedRecord(TLS_CT_ALERT, msg)
  else if FState <> tsClientStart then
    QueueRawRecord(TLS_CT_ALERT, msg);
end;

procedure TTlsEngine.QueueDummyCcs;
begin
  if not FMiddleboxCcsSent then
  begin
    FMiddleboxCcsSent := true;
    QueueRawRecord(TLS_CT_CHANGE_CIPHER_SPEC, #$01);
  end;
end;

procedure TTlsEngine.AppendHandshakeAndQueue(MsgType: Byte; const Body: string;
                                             Encrypted: Boolean);
var
  msg: string;
begin
  msg := Chr(MsgType) + PutU24(Length(Body)) + Body;
  FTranscript := FTranscript + msg;
  if Encrypted then
    QueueEncryptedRecord(TLS_CT_HANDSHAKE, msg)
  else
    QueueRawRecord(TLS_CT_HANDSHAKE, msg);
end;

procedure TTlsEngine.DeriveHandshakeKeys(const SharedSecret: string);
var
  hLen: Integer;
  zeros, emptyHash, earlySecret, derived1, th: string;
begin
  hLen := HashSize(FHashAlg);
  zeros := RepeatChar(#0, hLen);
  emptyHash := HashBytes(FHashAlg, '');
  earlySecret := HkdfExtract(FHashAlg, zeros, zeros);
  derived1 := TlsDeriveSecret(FHashAlg, earlySecret, 'derived', emptyHash);
  FHandshakeSecret := HkdfExtract(FHashAlg, derived1, SharedSecret);
  th := HashBytes(FHashAlg, FTranscript);
  FClientHsSecret := TlsDeriveSecret(FHashAlg, FHandshakeSecret, 'c hs traffic', th);
  FServerHsSecret := TlsDeriveSecret(FHashAlg, FHandshakeSecret, 's hs traffic', th);
end;

procedure TTlsEngine.DeriveApplicationKeys(const TranscriptAtServerFinished: string);
var
  hLen: Integer;
  zeros, emptyHash, derived2, th: string;
begin
  hLen := HashSize(FHashAlg);
  zeros := RepeatChar(#0, hLen);
  emptyHash := HashBytes(FHashAlg, '');
  derived2 := TlsDeriveSecret(FHashAlg, FHandshakeSecret, 'derived', emptyHash);
  FMasterSecret := HkdfExtract(FHashAlg, derived2, zeros);
  th := HashBytes(FHashAlg, TranscriptAtServerFinished);
  FClientAppSecret := TlsDeriveSecret(FHashAlg, FMasterSecret, 'c ap traffic', th);
  FServerAppSecret := TlsDeriveSecret(FHashAlg, FMasterSecret, 's ap traffic', th);
end;

function TTlsEngine.IsSuiteAllowedClient(Suite: Word): Boolean;
var
  i: Integer;
begin
  if (Suite <> TLS_AES_128_GCM_SHA256) and
     (Suite <> TLS_AES_256_GCM_SHA384) and
     (Suite <> TLS_CHACHA20_POLY1305_SHA256) then
    exit(false);
  if (FClientCfg = nil) or (Length(FClientCfg.CipherSuites) = 0) then
    exit(true);
  for i := 0 to High(FClientCfg.CipherSuites) do
    if FClientCfg.CipherSuites[i] = Suite then
      exit(true);
  Result := false;
end;

function TTlsEngine.ChooseServerSuite(const ClientSuites: array of Word; out Chosen: Word): Boolean;
const
  DefaultSuites: array[0..2] of Word = (
    TLS_AES_128_GCM_SHA256,
    TLS_CHACHA20_POLY1305_SHA256,
    TLS_AES_256_GCM_SHA384
  );
var
  i, j: Integer;
  s: Word;
begin
  Result := false;
  Chosen := 0;
  if (FServerCfg <> nil) and (Length(FServerCfg.CipherSuites) > 0) then
  begin
    for i := 0 to High(FServerCfg.CipherSuites) do
    begin
      s := FServerCfg.CipherSuites[i];
      for j := 0 to High(ClientSuites) do
        if ClientSuites[j] = s then
        begin
          Chosen := s;
          exit(true);
        end;
    end;
    exit(false);
  end;
  for i := 0 to High(DefaultSuites) do
  begin
    s := DefaultSuites[i];
    for j := 0 to High(ClientSuites) do
      if ClientSuites[j] = s then
      begin
        Chosen := s;
        exit(true);
      end;
  end;
end;

function TTlsEngine.ChooseServerAlpn(const ClientAlpns: array of string): string;
var
  i, j: Integer;
begin
  Result := '';
  if (FServerCfg = nil) or (Length(FServerCfg.AlpnProtocols) = 0) or
     (Length(ClientAlpns) = 0) then
    exit;
  for i := 0 to High(FServerCfg.AlpnProtocols) do
    for j := 0 to High(ClientAlpns) do
      if FServerCfg.AlpnProtocols[i] = ClientAlpns[j] then
        exit(FServerCfg.AlpnProtocols[i]);
end;

procedure TTlsEngine.BuildAndSendClientHello(ForHrrGroup: Word);
var
  rnd, sessId, suitesBytes, exts, sniList, alpnList, groupsBytes, sigBytes, sharesBytes: string;
  ipNorm: string;
  i: Integer;
  wantGroups, shareGroups: array of Word;
  g: Word;
  body: string;
begin
  rnd := RandomBytes(32);
  sessId := RandomBytes(32);

  if (FClientCfg <> nil) and (Length(FClientCfg.CipherSuites) > 0) then
  begin
    suitesBytes := '';
    for i := 0 to High(FClientCfg.CipherSuites) do
      suitesBytes := suitesBytes + PutU16(FClientCfg.CipherSuites[i]);
  end
  else
    suitesBytes := PutU16(TLS_AES_128_GCM_SHA256) +
                   PutU16(TLS_CHACHA20_POLY1305_SHA256) +
                   PutU16(TLS_AES_256_GCM_SHA384);

  if (FClientCfg <> nil) and (Length(FClientCfg.SupportedGroups) > 0) then
  begin
    SetLength(wantGroups, Length(FClientCfg.SupportedGroups));
    for i := 0 to High(FClientCfg.SupportedGroups) do
      wantGroups[i] := FClientCfg.SupportedGroups[i];
  end
  else
  begin
    SetLength(wantGroups, 2);
    wantGroups[0] := TLS_GROUP_X25519;
    wantGroups[1] := TLS_GROUP_SECP256R1;
  end;

  if ForHrrGroup <> 0 then
  begin
    SetLength(shareGroups, 1);
    shareGroups[0] := ForHrrGroup;
  end
  else if (FClientCfg <> nil) and (Length(FClientCfg.KeyShareGroups) > 0) then
  begin
    SetLength(shareGroups, Length(FClientCfg.KeyShareGroups));
    for i := 0 to High(FClientCfg.KeyShareGroups) do
      shareGroups[i] := FClientCfg.KeyShareGroups[i];
  end
  else
  begin
    SetLength(shareGroups, 1);
    shareGroups[0] := wantGroups[0];
  end;

  FHasX25519Share := false;
  FHasP256Share := false;
  sharesBytes := '';
  for i := 0 to High(shareGroups) do
  begin
    g := shareGroups[i];
    if g = TLS_GROUP_X25519 then
    begin
      FX25519Priv := RandomBytes(32);
      FX25519Pub := X25519PublicKey(FX25519Priv);
      FHasX25519Share := true;
      sharesBytes := sharesBytes + PutU16(TLS_GROUP_X25519) +
                     PutU16(Word(Length(FX25519Pub))) + FX25519Pub;
    end
    else if g = TLS_GROUP_SECP256R1 then
    begin
      FP256Priv := GenerateRandomP256Scalar;
      FP256Pub := P256PublicKey(FP256Priv);
      FHasP256Share := true;
      sharesBytes := sharesBytes + PutU16(TLS_GROUP_SECP256R1) +
                     PutU16(Word(Length(FP256Pub))) + FP256Pub;
    end;
  end;

  exts := '';
  { server_name ($0000): RFC 6066 forbids IPv4 literals in SNI host_name }
  if (FServerName <> '') and not IsIpv4Literal(FServerName, ipNorm) then
  begin
    sniList := #$00 + PutU16(Word(Length(FServerName))) + FServerName;
    exts := exts + PutU16($0000) + PutU16(Word(Length(sniList) + 2)) +
            PutU16(Word(Length(sniList))) + sniList;
  end;

  { supported_versions ($002B): TLS 1.3 ($0304) }
  exts := exts + PutU16($002B) + PutU16(3) + #$02 + PutU16($0304);

  { supported_groups ($000A) }
  groupsBytes := '';
  for i := 0 to High(wantGroups) do
    groupsBytes := groupsBytes + PutU16(wantGroups[i]);
  exts := exts + PutU16($000A) + PutU16(Word(Length(groupsBytes) + 2)) +
          PutU16(Word(Length(groupsBytes))) + groupsBytes;

  { signature_algorithms ($000D) }
  sigBytes := PutU16(TLS_SIG_ECDSA_SECP256R1_SHA256) +
              PutU16(TLS_SIG_ED25519) +
              PutU16(TLS_SIG_RSA_PSS_RSAE_SHA256) +
              PutU16(TLS_SIG_ECDSA_SECP384R1_SHA384) +
              PutU16(TLS_SIG_RSA_PSS_RSAE_SHA384) +
              PutU16(TLS_SIG_RSA_PSS_RSAE_SHA512);
  exts := exts + PutU16($000D) + PutU16(Word(Length(sigBytes) + 2)) +
          PutU16(Word(Length(sigBytes))) + sigBytes;

  { psk_key_exchange_modes ($002D): psk_dhe_ke (1) }
  exts := exts + PutU16($002D) + PutU16(2) + #$01#$01;

  { key_share ($0033) }
  exts := exts + PutU16($0033) + PutU16(Word(Length(sharesBytes) + 2)) +
          PutU16(Word(Length(sharesBytes))) + sharesBytes;

  { ALPN ($0010) }
  if (FClientCfg <> nil) and (Length(FClientCfg.AlpnProtocols) > 0) then
  begin
    alpnList := '';
    for i := 0 to High(FClientCfg.AlpnProtocols) do
      if FClientCfg.AlpnProtocols[i] <> '' then
        alpnList := alpnList + Chr(Length(FClientCfg.AlpnProtocols[i])) +
                    FClientCfg.AlpnProtocols[i];
    if alpnList <> '' then
      exts := exts + PutU16($0010) + PutU16(Word(Length(alpnList) + 2)) +
              PutU16(Word(Length(alpnList))) + alpnList;
  end;

  body := PutU16($0303) +
          rnd +
          Chr(Length(sessId)) + sessId +
          PutU16(Word(Length(suitesBytes))) + suitesBytes +
          #$01#$00 +
          PutU16(Word(Length(exts))) + exts;

  AppendHandshakeAndQueue(TLS_HS_CLIENT_HELLO, body, false);
  FState := tsClientWaitServerHello;
end;

procedure TTlsEngine.StartClient;
begin
  if (FRole = trClient) and (FState = tsClientStart) then
    BuildAndSendClientHello(0);
end;

procedure TTlsEngine.ClientOnServerHello(const Body, FullMsg: string);
var
  p, n, sessLen, extTotal, extEnd, extLen: Integer;
  legacyVer, suite, extType, verVal, groupVal, keyLen: Word;
  rnd, peerKey, shared, ch1Hash: string;
  isHrr, gotVer, gotShare: Boolean;
begin
  n := Length(Body);
  if n < 38 then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated ServerHello');
    exit;
  end;
  legacyVer := GetU16(Body, 1);
  if legacyVer <> $0303 then
  begin
    Fail(TLS_ALERT_PROTOCOL_VERSION, 'nettls: unexpected ServerHello legacy_version');
    exit;
  end;
  rnd := Copy(Body, 3, 32);
  isHrr := rnd = TLS_HRR_RANDOM;
  sessLen := Ord(Body[35]);
  p := 36 + sessLen;
  if p + 4 > n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: malformed ServerHello session_id');
    exit;
  end;
  suite := GetU16(Body, p);
  if not IsSuiteAllowedClient(suite) then
  begin
    Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: server selected disallowed cipher suite');
    exit;
  end;
  if Ord(Body[p + 2]) <> 0 then
  begin
    Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: non-zero compression method');
    exit;
  end;
  p := p + 3;
  if p + 1 > n then
  begin
    Fail(TLS_ALERT_MISSING_EXTENSION, 'nettls: ServerHello has no extensions');
    exit;
  end;
  extTotal := GetU16(Body, p);
  p := p + 2;
  if p + extTotal - 1 <> n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ServerHello extensions length mismatch');
    exit;
  end;

  gotVer := false;
  gotShare := false;
  groupVal := 0;
  peerKey := '';
  while p <= n do
  begin
    if p + 3 > n then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated ServerHello extension');
      exit;
    end;
    extType := GetU16(Body, p);
    extLen := GetU16(Body, p + 2);
    p := p + 4;
    extEnd := p + extLen - 1;
    if extEnd > n then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ServerHello extension overflows');
      exit;
    end;
    if extType = $002B then
    begin
      if extLen <> 2 then
      begin
        Fail(TLS_ALERT_DECODE_ERROR, 'nettls: invalid supported_versions in ServerHello');
        exit;
      end;
      verVal := GetU16(Body, p);
      if verVal <> $0304 then
      begin
        Fail(TLS_ALERT_PROTOCOL_VERSION, 'nettls: server did not negotiate TLS 1.3');
        exit;
      end;
      gotVer := true;
    end
    else if extType = $0033 then
    begin
      if isHrr then
      begin
        if extLen <> 2 then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: invalid HRR key_share');
          exit;
        end;
        groupVal := GetU16(Body, p);
        gotShare := true;
      end
      else
      begin
        if extLen < 4 then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: invalid ServerHello key_share');
          exit;
        end;
        groupVal := GetU16(Body, p);
        keyLen := GetU16(Body, p + 2);
        if 4 + Integer(keyLen) <> extLen then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ServerHello key_share length mismatch');
          exit;
        end;
        peerKey := Copy(Body, p + 4, keyLen);
        gotShare := true;
      end;
    end;
    p := extEnd + 1;
  end;

  if not gotVer or not gotShare then
  begin
    Fail(TLS_ALERT_MISSING_EXTENSION, 'nettls: ServerHello missing supported_versions or key_share');
    exit;
  end;

  if not FHrrDone then
  begin
    FCipherSuite := suite;
    FHashAlg := SuiteHash(suite);
  end
  else if suite <> FCipherSuite then
  begin
    Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: ServerHello changed cipher suite after HRR');
    exit;
  end;

  if isHrr then
  begin
    if FHrrDone then
    begin
      Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: second HelloRetryRequest received');
      exit;
    end;
    if (groupVal <> TLS_GROUP_X25519) and (groupVal <> TLS_GROUP_SECP256R1) then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: unsupported HRR key_share group');
      exit;
    end;
    if ((groupVal = TLS_GROUP_X25519) and FHasX25519Share) or
       ((groupVal = TLS_GROUP_SECP256R1) and FHasP256Share) then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: HRR requested group already offered');
      exit;
    end;
    { RFC 8446 section 4.4.1: replace ClientHello1 with message_hash }
    ch1Hash := HashBytes(FHashAlg, FTranscript);
    FTranscript := Chr(TLS_HS_MESSAGE_HASH) + PutU24(Length(ch1Hash)) + ch1Hash + FullMsg;
    FHrrDone := true;
    QueueDummyCcs;
    BuildAndSendClientHello(groupVal);
    exit;
  end;

  { Complete ECDHE }
  if groupVal = TLS_GROUP_X25519 then
  begin
    if not FHasX25519Share or (Length(peerKey) <> 32) or
       not X25519Shared(FX25519Priv, peerKey, shared) then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: invalid X25519 server key_share');
      exit;
    end;
  end
  else if groupVal = TLS_GROUP_SECP256R1 then
  begin
    if not FHasP256Share or (Length(peerKey) <> 65) or
       not P256Shared(FP256Priv, peerKey, shared) then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: invalid P-256 server key_share');
      exit;
    end;
  end
  else
  begin
    Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: server chose unoffered key_share group');
    exit;
  end;

  FNegotiatedGroup := groupVal;
  FTranscript := FTranscript + FullMsg;
  DeriveHandshakeKeys(shared);
  SetupCipher(FReadCipher, FCipherSuite, FServerHsSecret);
  FState := tsClientWaitEncryptedExtensions;
end;

procedure TTlsEngine.ClientOnEncryptedExtensions(const Body: string);
var
  p, n, extTotal, extLen, extEnd, listLen, protoLen, i: Integer;
  extType: Word;
  proto: string;
  matched: Boolean;
begin
  n := Length(Body);
  if n < 2 then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated EncryptedExtensions');
    exit;
  end;
  extTotal := GetU16(Body, 1);
  if 2 + extTotal <> n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: EncryptedExtensions length mismatch');
    exit;
  end;
  p := 3;
  while p <= n do
  begin
    if p + 3 > n then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated extension in EncryptedExtensions');
      exit;
    end;
    extType := GetU16(Body, p);
    extLen := GetU16(Body, p + 2);
    p := p + 4;
    extEnd := p + extLen - 1;
    if extEnd > n then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: EncryptedExtensions overflow');
      exit;
    end;
    if extType = $0010 then
    begin
      if extLen < 4 then
      begin
        Fail(TLS_ALERT_DECODE_ERROR, 'nettls: malformed ALPN in EncryptedExtensions');
        exit;
      end;
      listLen := GetU16(Body, p);
      protoLen := Ord(Body[p + 2]);
      if (2 + listLen <> extLen) or (1 + protoLen <> listLen) then
      begin
        Fail(TLS_ALERT_DECODE_ERROR, 'nettls: Server ALPN must name one protocol');
        exit;
      end;
      proto := Copy(Body, p + 3, protoLen);
      matched := false;
      if (FClientCfg <> nil) and (Length(FClientCfg.AlpnProtocols) > 0) then
        for i := 0 to High(FClientCfg.AlpnProtocols) do
          if FClientCfg.AlpnProtocols[i] = proto then
            matched := true;
      if not matched then
      begin
        Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: server selected unoffered ALPN "' + proto + '"');
        exit;
      end;
      FNegotiatedAlpn := proto;
    end;
    p := extEnd + 1;
  end;
  FState := tsClientWaitCert;
end;

procedure TTlsEngine.ClientOnCertificate(const Body: string);
var
  p, n, ctxLen, listLen, listEnd, certLen, extLen, count: Integer;
  c: TX509Cert;
  store: TTlsRootStore;
  verifyUnix: Int64;
  errMsg: string;
begin
  ClearPeerChain;
  n := Length(Body);
  if n < 4 then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated Certificate message');
    exit;
  end;
  ctxLen := Ord(Body[1]);
  p := 2 + ctxLen;
  if p + 2 > n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: invalid Certificate request_context');
    exit;
  end;
  listLen := GetU24(Body, p);
  p := p + 3;
  listEnd := p + listLen - 1;
  if listEnd <> n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: Certificate list length mismatch');
    exit;
  end;
  count := 0;
  while p <= listEnd do
  begin
    if p + 2 > listEnd then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated CertificateEntry');
      exit;
    end;
    certLen := GetU24(Body, p);
    p := p + 3;
    if (certLen <= 0) or (p + certLen - 1 + 2 > listEnd) then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: CertificateEntry overflows');
      exit;
    end;
    if not TX509Cert.TryParseDer(Copy(Body, p, certLen), c) then
    begin
      Fail(TLS_ALERT_BAD_CERTIFICATE, 'nettls: invalid X.509 DER in server Certificate');
      exit;
    end;
    SetLength(FPeerChain, count + 1);
    FPeerChain[count] := c;
    Inc(count);
    p := p + certLen;
    extLen := GetU16(Body, p);
    p := p + 2 + extLen;
    if p - 1 > listEnd then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: CertificateEntry extensions overflow');
      exit;
    end;
  end;
  if count = 0 then
  begin
    Fail(TLS_ALERT_BAD_CERTIFICATE, 'nettls: server sent empty certificate chain');
    exit;
  end;

  if (FClientCfg = nil) or not FClientCfg.InsecureSkipVerify then
  begin
    if (FClientCfg <> nil) and (FClientCfg.RootStore <> nil) then
      store := FClientCfg.RootStore
    else
      store := TlsSystemRoots;
    if FClientCfg <> nil then
      verifyUnix := FClientCfg.VerifyTimeUnix
    else
      verifyUnix := 0;
    if not store.VerifyChain(FPeerChain, FServerName, verifyUnix, errMsg) then
    begin
      Fail(TLS_ALERT_BAD_CERTIFICATE, 'nettls: ' + errMsg);
      exit;
    end;
  end;
  FState := tsClientWaitCertVerify;
end;

procedure TTlsEngine.ClientOnCertificateVerify(const Body, PreVerifyTranscript: string);
var
  scheme, sigLen: Word;
  sig, th, signedMsg: string;
  leaf: TX509Cert;
  ok: Boolean;
begin
  if Length(Body) < 4 then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated CertificateVerify');
    exit;
  end;
  scheme := GetU16(Body, 1);
  sigLen := GetU16(Body, 3);
  if 4 + Integer(sigLen) <> Length(Body) then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: CertificateVerify signature length mismatch');
    exit;
  end;
  sig := Copy(Body, 5, sigLen);
  leaf := PeerCert;
  if leaf = nil then
  begin
    Fail(TLS_ALERT_BAD_CERTIFICATE, 'nettls: missing peer certificate');
    exit;
  end;
  th := HashBytes(FHashAlg, PreVerifyTranscript);
  signedMsg := RepeatChar(#$20, 64) + 'TLS 1.3, server CertificateVerify' + #0 + th;
  ok := false;
  case scheme of
    TLS_SIG_ED25519:
      if leaf.KeyKind = tkEd25519 then
        ok := Ed25519Verify(leaf.PublicKey, signedMsg, sig);
    TLS_SIG_ECDSA_SECP256R1_SHA256:
      if leaf.KeyKind = tkEcP256 then
        ok := EcdsaP256Verify(leaf.PublicKey, HashBytes(haSha256, signedMsg), sig);
    TLS_SIG_ECDSA_SECP384R1_SHA384:
      if leaf.KeyKind = tkEcP384 then
        ok := EcdsaP384Verify(leaf.PublicKey, HashBytes(haSha384, signedMsg), sig);
    TLS_SIG_RSA_PSS_RSAE_SHA256:
      if leaf.KeyKind = tkRsa then
        ok := RsaVerifyPss(haSha256, leaf.PublicKey, leaf.RsaExponent, signedMsg, sig, -1);
    TLS_SIG_RSA_PSS_RSAE_SHA384:
      if leaf.KeyKind = tkRsa then
        ok := RsaVerifyPss(haSha384, leaf.PublicKey, leaf.RsaExponent, signedMsg, sig, -1);
    TLS_SIG_RSA_PSS_RSAE_SHA512:
      if leaf.KeyKind = tkRsa then
        ok := RsaVerifyPss(haSha512, leaf.PublicKey, leaf.RsaExponent, signedMsg, sig, -1);
  end;
  if not ok then
  begin
    Fail(TLS_ALERT_DECRYPT_ERROR, 'nettls: server CertificateVerify signature check failed');
    exit;
  end;
  FState := tsClientWaitFinished;
end;

procedure TTlsEngine.ClientOnFinished(const Body, PreFinishedTranscript: string);
var
  finKey, expected, clientFinKey, clientVerify: string;
begin
  finKey := TlsHkdfExpandLabel(FHashAlg, FServerHsSecret, 'finished', '', HashSize(FHashAlg));
  expected := HmacBytes(FHashAlg, finKey, HashBytes(FHashAlg, PreFinishedTranscript));
  if not ConstantTimeEquals(Body, expected) then
  begin
    Fail(TLS_ALERT_DECRYPT_ERROR, 'nettls: server Finished verify_data mismatch');
    exit;
  end;

  { Derive application secrets at ClientHello..ServerFinished }
  DeriveApplicationKeys(FTranscript);

  { Send dummy CCS + Client Finished under ClientHsTrafficSecret }
  QueueDummyCcs;
  SetupCipher(FWriteCipher, FCipherSuite, FClientHsSecret);
  clientFinKey := TlsHkdfExpandLabel(FHashAlg, FClientHsSecret, 'finished', '', HashSize(FHashAlg));
  clientVerify := HmacBytes(FHashAlg, clientFinKey, HashBytes(FHashAlg, FTranscript));
  AppendHandshakeAndQueue(TLS_HS_FINISHED, clientVerify, true);

  { Switch both directions to Application Traffic Secrets }
  SetupCipher(FReadCipher, FCipherSuite, FServerAppSecret);
  SetupCipher(FWriteCipher, FCipherSuite, FClientAppSecret);
  FTranscript := '';
  FState := tsConnected;
end;

procedure TTlsEngine.ServerOnClientHello(const Body, FullMsg: string);
var
  p, n, sessLen, suitesLen, compLen, extTotal, extLen, extEnd, subPos, subLen, i, j: Integer;
  extType, verVal, groupVal, keyLen, chosenSuite, chosenGroup, certSigScheme: Word;
  sessId, sniName, peerX25519, peerP256, serverPub, ephPriv, shared: string;
  shExts, shBody, eeExts, certEntries, cvSigned, cvSig, finKey, finData, ch1Hash: string;
  clientSuites, clientGroups, clientSigs, allowedGroups: array of Word;
  clientAlpns: array of string;
  hasTls13, sigOk: Boolean;
begin
  n := Length(Body);
  if n < 38 then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated ClientHello');
    exit;
  end;
  sessLen := Ord(Body[35]);
  if sessLen > 32 then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ClientHello session_id > 32 bytes');
    exit;
  end;
  sessId := Copy(Body, 36, sessLen);
  p := 36 + sessLen;
  if p + 3 > n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated ClientHello cipher_suites');
    exit;
  end;
  suitesLen := GetU16(Body, p);
  p := p + 2;
  if (suitesLen < 2) or ((suitesLen and 1) <> 0) or (p + suitesLen > n) then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: invalid ClientHello cipher_suites');
    exit;
  end;
  SetLength(clientSuites, suitesLen div 2);
  for i := 0 to High(clientSuites) do
    clientSuites[i] := GetU16(Body, p + i * 2);
  p := p + suitesLen;

  compLen := Ord(Body[p]);
  p := p + 1 + compLen;
  if p + 1 > n then
  begin
    Fail(TLS_ALERT_MISSING_EXTENSION, 'nettls: ClientHello missing extensions');
    exit;
  end;
  extTotal := GetU16(Body, p);
  p := p + 2;
  if p + extTotal - 1 <> n then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ClientHello extensions length mismatch');
    exit;
  end;

  hasTls13 := false;
  sniName := '';
  peerX25519 := '';
  peerP256 := '';
  clientGroups := nil;
  clientSigs := nil;
  clientAlpns := nil;

  while p <= n do
  begin
    if p + 3 > n then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated ClientHello extension');
      exit;
    end;
    extType := GetU16(Body, p);
    extLen := GetU16(Body, p + 2);
    p := p + 4;
    extEnd := p + extLen - 1;
    if extEnd > n then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ClientHello extension overflows');
      exit;
    end;

    if extType = $0000 then
    begin
      { server_name }
      if extLen >= 5 then
      begin
        { the list is the whole extension: a length past it read outside Body }
        subLen := GetU16(Body, p);
        if 2 + subLen <> extLen then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ClientHello server_name length mismatch');
          exit;
        end;
        subPos := p + 2;
        while subPos <= extEnd do
        begin
          if subPos + 2 > extEnd then
          begin
            Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated server_name entry');
            exit;
          end;
          keyLen := GetU16(Body, subPos + 1);
          if subPos + 3 + Integer(keyLen) - 1 > extEnd then
          begin
            Fail(TLS_ALERT_DECODE_ERROR, 'nettls: server_name entry overflows');
            exit;
          end;
          if Ord(Body[subPos]) = 0 then
            sniName := Copy(Body, subPos + 3, keyLen);
          subPos := subPos + 3 + Integer(keyLen);
        end;
      end;
    end
    else if extType = $002B then
    begin
      { supported_versions }
      if extLen >= 3 then
      begin
        subLen := Ord(Body[p]);
        if (1 + subLen = extLen) and ((subLen and 1) = 0) then
          for i := 0 to (subLen div 2) - 1 do
          begin
            verVal := GetU16(Body, p + 1 + i * 2);
            if verVal = $0304 then
              hasTls13 := true;
          end;
      end;
    end
    else if extType = $000A then
    begin
      { supported_groups }
      if extLen >= 4 then
      begin
        subLen := GetU16(Body, p);
        if (2 + subLen = extLen) and ((subLen and 1) = 0) then
        begin
          SetLength(clientGroups, subLen div 2);
          for i := 0 to High(clientGroups) do
            clientGroups[i] := GetU16(Body, p + 2 + i * 2);
        end;
      end;
    end
    else if extType = $000D then
    begin
      { signature_algorithms }
      if extLen >= 4 then
      begin
        subLen := GetU16(Body, p);
        if (2 + subLen = extLen) and ((subLen and 1) = 0) then
        begin
          SetLength(clientSigs, subLen div 2);
          for i := 0 to High(clientSigs) do
            clientSigs[i] := GetU16(Body, p + 2 + i * 2);
        end;
      end;
    end
    else if extType = $0033 then
    begin
      { key_share }
      if extLen < 2 then
      begin
        Fail(TLS_ALERT_DECODE_ERROR, 'nettls: malformed ClientHello key_share');
        exit;
      end;
      subLen := GetU16(Body, p);
      if 2 + subLen <> extLen then
      begin
        Fail(TLS_ALERT_DECODE_ERROR, 'nettls: ClientHello key_share length mismatch');
        exit;
      end;
      subPos := p + 2;
      while subPos <= extEnd do
      begin
        if subPos + 3 > extEnd then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: truncated KeyShareEntry');
          exit;
        end;
        groupVal := GetU16(Body, subPos);
        keyLen := GetU16(Body, subPos + 2);
        subPos := subPos + 4;
        if subPos + Integer(keyLen) - 1 > extEnd then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: KeyShareEntry overflows');
          exit;
        end;
        if (groupVal = TLS_GROUP_X25519) and (peerX25519 = '') then
          peerX25519 := Copy(Body, subPos, keyLen)
        else if (groupVal = TLS_GROUP_SECP256R1) and (peerP256 = '') then
          peerP256 := Copy(Body, subPos, keyLen);
        subPos := subPos + Integer(keyLen);
      end;
    end
    else if extType = $0010 then
    begin
      { ALPN }
      if extLen >= 3 then
      begin
        subLen := GetU16(Body, p);
        if 2 + subLen = extLen then
        begin
          subPos := p + 2;
          while subPos <= extEnd do
          begin
            keyLen := Ord(Body[subPos]);
            Inc(subPos);
            if (keyLen = 0) or (subPos + Integer(keyLen) - 1 > extEnd) then
            begin
              Fail(TLS_ALERT_DECODE_ERROR, 'nettls: malformed ALPN entry');
              exit;
            end;
            j := Length(clientAlpns);
            SetLength(clientAlpns, j + 1);
            clientAlpns[j] := Copy(Body, subPos, keyLen);
            subPos := subPos + Integer(keyLen);
          end;
        end;
      end;
    end;
    p := extEnd + 1;
  end;

  if not hasTls13 then
  begin
    Fail(TLS_ALERT_PROTOCOL_VERSION, 'nettls: client did not offer TLS 1.3');
    exit;
  end;
  if not ChooseServerSuite(clientSuites, chosenSuite) then
  begin
    Fail(TLS_ALERT_HANDSHAKE_FAILURE, 'nettls: no common TLS 1.3 cipher suite');
    exit;
  end;
  if FHrrDone and (chosenSuite <> FCipherSuite) then
  begin
    Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: ClientHello2 incompatible with HRR cipher suite');
    exit;
  end;
  FCipherSuite := chosenSuite;
  FHashAlg := SuiteHash(chosenSuite);
  if sniName <> '' then
    FServerName := sniName;

  { Verify client accepts our leaf certificate's signature scheme }
  case FServerCfg.PrivKey.Kind of
    tkEd25519: certSigScheme := TLS_SIG_ED25519;
    tkEcP256:  certSigScheme := TLS_SIG_ECDSA_SECP256R1_SHA256;
    tkRsa:     certSigScheme := TLS_SIG_RSA_PSS_RSAE_SHA256;
  else
    certSigScheme := 0;
  end;
  sigOk := false;
  for i := 0 to High(clientSigs) do
    if clientSigs[i] = certSigScheme then
      sigOk := true;
  if not sigOk then
  begin
    Fail(TLS_ALERT_HANDSHAKE_FAILURE, 'nettls: client does not support server signature algorithm');
    exit;
  end;

  { ALPN selection }
  FNegotiatedAlpn := ChooseServerAlpn(clientAlpns);
  if (Length(FServerCfg.AlpnProtocols) > 0) and (Length(clientAlpns) > 0) and
     (FNegotiatedAlpn = '') then
  begin
    Fail(TLS_ALERT_NO_APPLICATION_PROTOCOL, 'nettls: no common ALPN protocol');
    exit;
  end;

  { Group selection }
  if Length(FServerCfg.SupportedGroups) > 0 then
  begin
    SetLength(allowedGroups, Length(FServerCfg.SupportedGroups));
    for i := 0 to High(FServerCfg.SupportedGroups) do
      allowedGroups[i] := FServerCfg.SupportedGroups[i];
  end
  else
  begin
    SetLength(allowedGroups, 2);
    allowedGroups[0] := TLS_GROUP_X25519;
    allowedGroups[1] := TLS_GROUP_SECP256R1;
  end;

  { 1. Check if client already sent a key_share for one of our allowed groups }
  chosenGroup := 0;
  for i := 0 to High(allowedGroups) do
  begin
    if (allowedGroups[i] = TLS_GROUP_X25519) and (peerX25519 <> '') then
    begin
      chosenGroup := TLS_GROUP_X25519;
      break;
    end;
    if (allowedGroups[i] = TLS_GROUP_SECP256R1) and (peerP256 <> '') then
    begin
      chosenGroup := TLS_GROUP_SECP256R1;
      break;
    end;
  end;

  { 2. Otherwise check for common group in supported_groups -> HelloRetryRequest }
  if chosenGroup = 0 then
  begin
    if FHrrDone then
    begin
      Fail(TLS_ALERT_HANDSHAKE_FAILURE, 'nettls: ClientHello2 did not provide requested key_share');
      exit;
    end;
    for i := 0 to High(allowedGroups) do
    begin
      for j := 0 to High(clientGroups) do
        if allowedGroups[i] = clientGroups[j] then
        begin
          chosenGroup := allowedGroups[i];
          break;
        end;
      if chosenGroup <> 0 then
        break;
    end;
    if chosenGroup = 0 then
    begin
      Fail(TLS_ALERT_HANDSHAKE_FAILURE, 'nettls: no common ECDHE group');
      exit;
    end;
    ch1Hash := HashBytes(FHashAlg, FullMsg);
    FTranscript := Chr(TLS_HS_MESSAGE_HASH) + PutU24(Length(ch1Hash)) + ch1Hash;
    shExts := PutU16($002B) + PutU16(2) + PutU16($0304) +
              PutU16($0033) + PutU16(2) + PutU16(chosenGroup);
    shBody := PutU16($0303) +
              TLS_HRR_RANDOM +
              Chr(Length(sessId)) + sessId +
              PutU16(FCipherSuite) +
              #$00 +
              PutU16(Word(Length(shExts))) + shExts;
    AppendHandshakeAndQueue(TLS_HS_SERVER_HELLO, shBody, false);
    if sessId <> '' then
      QueueDummyCcs;
    FHrrDone := true;
    FState := tsServerWaitClientHello2;
    exit;
  end;

  { Compute ECDHE shared secret }
  if chosenGroup = TLS_GROUP_X25519 then
  begin
    if Length(peerX25519) <> 32 then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: invalid client X25519 key_share length');
      exit;
    end;
    ephPriv := RandomBytes(32);
    serverPub := X25519PublicKey(ephPriv);
    if not X25519Shared(ephPriv, peerX25519, shared) then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: low-order client X25519 key_share');
      exit;
    end;
  end
  else
  begin
    if Length(peerP256) <> 65 then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: invalid client P-256 key_share length');
      exit;
    end;
    ephPriv := GenerateRandomP256Scalar;
    serverPub := P256PublicKey(ephPriv);
    if not P256Shared(ephPriv, peerP256, shared) then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: invalid client P-256 point');
      exit;
    end;
  end;

  FNegotiatedGroup := chosenGroup;
  FTranscript := FTranscript + FullMsg;

  { ServerHello }
  shExts := PutU16($002B) + PutU16(2) + PutU16($0304) +
            PutU16($0033) + PutU16(Word(4 + Length(serverPub))) +
            PutU16(chosenGroup) + PutU16(Word(Length(serverPub))) + serverPub;
  shBody := PutU16($0303) +
            RandomBytes(32) +
            Chr(Length(sessId)) + sessId +
            PutU16(FCipherSuite) +
            #$00 +
            PutU16(Word(Length(shExts))) + shExts;
  AppendHandshakeAndQueue(TLS_HS_SERVER_HELLO, shBody, false);
  if sessId <> '' then
    QueueDummyCcs;

  { Derive Handshake Traffic Secrets }
  DeriveHandshakeKeys(shared);
  SetupCipher(FWriteCipher, FCipherSuite, FServerHsSecret);
  SetupCipher(FReadCipher, FCipherSuite, FClientHsSecret);

  { EncryptedExtensions }
  eeExts := '';
  if FNegotiatedAlpn <> '' then
  begin
    eeExts := Chr(Length(FNegotiatedAlpn)) + FNegotiatedAlpn;
    eeExts := PutU16(Word(Length(eeExts))) + eeExts;
    eeExts := PutU16($0010) + PutU16(Word(Length(eeExts))) + eeExts;
  end;
  AppendHandshakeAndQueue(TLS_HS_ENCRYPTED_EXTENSIONS, PutU16(Word(Length(eeExts))) + eeExts, true);

  { Certificate }
  certEntries := '';
  for i := 0 to FServerCfg.CertCount - 1 do
    certEntries := certEntries +
                   PutU24(Length(FServerCfg.GetCert(i).RawDer)) +
                   FServerCfg.GetCert(i).RawDer +
                   PutU16(0);
  AppendHandshakeAndQueue(TLS_HS_CERTIFICATE,
    #$00 + PutU24(Length(certEntries)) + certEntries, true);

  { CertificateVerify }
  cvSigned := RepeatChar(#$20, 64) + 'TLS 1.3, server CertificateVerify' + #0 +
              HashBytes(FHashAlg, FTranscript);
  case FServerCfg.PrivKey.Kind of
    tkEd25519:
      cvSig := Ed25519Sign(FServerCfg.PrivKey.PrivBytes, cvSigned);
    tkEcP256:
      cvSig := EcdsaP256Sign(FServerCfg.PrivKey.PrivBytes, HashBytes(haSha256, cvSigned));
    tkRsa:
      cvSig := RsaSignPss(haSha256, FServerCfg.PrivKey.PubBytes,
                          FServerCfg.PrivKey.PrivBytes, cvSigned);
  end;
  AppendHandshakeAndQueue(TLS_HS_CERTIFICATE_VERIFY,
    PutU16(certSigScheme) + PutU16(Word(Length(cvSig))) + cvSig, true);

  { Server Finished }
  finKey := TlsHkdfExpandLabel(FHashAlg, FServerHsSecret, 'finished', '', HashSize(FHashAlg));
  finData := HmacBytes(FHashAlg, finKey, HashBytes(FHashAlg, FTranscript));
  AppendHandshakeAndQueue(TLS_HS_FINISHED, finData, true);

  { Derive Application Traffic Secrets & switch server write key immediately }
  DeriveApplicationKeys(FTranscript);
  SetupCipher(FWriteCipher, FCipherSuite, FServerAppSecret);
  FState := tsServerWaitFinished;
end;

procedure TTlsEngine.ServerOnFinished(const Body, PreFinishedTranscript: string);
var
  finKey, expected: string;
begin
  finKey := TlsHkdfExpandLabel(FHashAlg, FClientHsSecret, 'finished', '', HashSize(FHashAlg));
  expected := HmacBytes(FHashAlg, finKey, HashBytes(FHashAlg, PreFinishedTranscript));
  if not ConstantTimeEquals(Body, expected) then
  begin
    Fail(TLS_ALERT_DECRYPT_ERROR, 'nettls: client Finished verify_data mismatch');
    exit;
  end;
  SetupCipher(FReadCipher, FCipherSuite, FClientAppSecret);
  FTranscript := '';
  FState := tsConnected;
end;

procedure TTlsEngine.OnPostHandshakeMsg(MsgType: Byte; const Body: string);
var
  reqByte: Byte;
  nextReadSecret, nextWriteSecret, kuMsg: string;
begin
  if MsgType = TLS_HS_NEW_SESSION_TICKET then
  begin
    if FRole <> trClient then
      Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: server received NewSessionTicket');
    exit;
  end;
  if MsgType = TLS_HS_KEY_UPDATE then
  begin
    if Length(Body) <> 1 then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: invalid KeyUpdate length');
      exit;
    end;
    reqByte := Ord(Body[1]);
    if reqByte > 1 then
    begin
      Fail(TLS_ALERT_ILLEGAL_PARAMETER, 'nettls: invalid KeyUpdate request_update');
      exit;
    end;
    nextReadSecret := TlsHkdfExpandLabel(FHashAlg, FReadCipher.Secret, 'traffic upd', '',
                                         HashSize(FHashAlg));
    SetupCipher(FReadCipher, FCipherSuite, nextReadSecret);
    { one answer for the requests that come before it leaves (RFC 8446,
      4.6.3): a peer that asks and does not read cannot make FOutBuf grow }
    if (reqByte = 1) and not FKeyUpdateAnswered then
    begin
      FKeyUpdateAnswered := true;
      kuMsg := Chr(TLS_HS_KEY_UPDATE) + PutU24(1) + #$00;
      QueueEncryptedRecord(TLS_CT_HANDSHAKE, kuMsg);
      nextWriteSecret := TlsHkdfExpandLabel(FHashAlg, FWriteCipher.Secret, 'traffic upd', '',
                                            HashSize(FHashAlg));
      SetupCipher(FWriteCipher, FCipherSuite, nextWriteSecret);
    end;
    exit;
  end;
  Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: unexpected post-handshake message');
end;

procedure TTlsEngine.HandleHandshakeMsg(MsgType: Byte; const Body, FullMsg: string);
var
  prevTranscript: string;
begin
  if FState = tsConnected then
  begin
    OnPostHandshakeMsg(MsgType, Body);
    exit;
  end;
  case FState of
    tsClientWaitServerHello:
      if MsgType = TLS_HS_SERVER_HELLO then
        ClientOnServerHello(Body, FullMsg)
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected ServerHello');
    tsClientWaitEncryptedExtensions:
      if MsgType = TLS_HS_ENCRYPTED_EXTENSIONS then
      begin
        FTranscript := FTranscript + FullMsg;
        ClientOnEncryptedExtensions(Body);
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected EncryptedExtensions');
    tsClientWaitCert:
      if MsgType = TLS_HS_CERTIFICATE then
      begin
        FTranscript := FTranscript + FullMsg;
        ClientOnCertificate(Body);
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected Certificate');
    tsClientWaitCertVerify:
      if MsgType = TLS_HS_CERTIFICATE_VERIFY then
      begin
        prevTranscript := FTranscript;
        FTranscript := FTranscript + FullMsg;
        ClientOnCertificateVerify(Body, prevTranscript);
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected CertificateVerify');
    tsClientWaitFinished:
      if MsgType = TLS_HS_FINISHED then
      begin
        prevTranscript := FTranscript;
        FTranscript := FTranscript + FullMsg;
        ClientOnFinished(Body, prevTranscript);
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected server Finished');
    tsServerWaitClientHello, tsServerWaitClientHello2:
      if MsgType = TLS_HS_CLIENT_HELLO then
        ServerOnClientHello(Body, FullMsg)
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected ClientHello');
    tsServerWaitFinished:
      if MsgType = TLS_HS_FINISHED then
      begin
        prevTranscript := FTranscript;
        FTranscript := FTranscript + FullMsg;
        ServerOnFinished(Body, prevTranscript);
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: expected client Finished');
  end;
end;

procedure TTlsEngine.ProcessHandshakeBytes(const Data: string);
var
  p, n, msgLen: Integer;
  msgType: Byte;
  wasActive: Boolean;
  prevReadSeq: QWord;
begin
  if Data = '' then
  begin
    Fail(TLS_ALERT_DECODE_ERROR, 'nettls: empty handshake record');
    exit;
  end;
  FHsBuf := FHsBuf + Data;
  p := 1;
  n := Length(FHsBuf);
  while (not FFailed) and (p + 3 <= n) do
  begin
    msgType := Ord(FHsBuf[p]);
    msgLen := GetU24(FHsBuf, p + 1);
    if msgLen > 262144 then
    begin
      Fail(TLS_ALERT_DECODE_ERROR, 'nettls: handshake message exceeds 256 KB');
      exit;
    end;
    if p + 4 + msgLen - 1 > n then
      break;
    wasActive := FReadCipher.Active;
    prevReadSeq := FReadCipher.Seq;
    HandleHandshakeMsg(msgType, Copy(FHsBuf, p + 4, msgLen), Copy(FHsBuf, p, 4 + msgLen));
    p := p + 4 + msgLen;
    { RFC 8446 section 5.1: handshake messages MUST NOT span key changes }
    if (not FFailed) and (p <= n) then
      if (FReadCipher.Active <> wasActive) or
         (FReadCipher.Active and (FReadCipher.Seq = 0) and (prevReadSeq > 0)) then
      begin
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: handshake record spans key change');
        exit;
      end;
  end;
  if p > 1 then
    FHsBuf := Copy(FHsBuf, p, n - p + 1);
end;

function TTlsEngine.FeedCiphertext(P: Pointer; Len: Integer): Boolean;
var
  s: string;
begin
  Result := false;
  if (Len <= 0) or FFailed or (FState = tsClosed) then
    exit;
  SetLength(s, Len);
  unsafe
  Move(PAnsiChar(P)^, s[1], Len);
  end;
  Result := FeedCiphertextStr(s);
end;

function TTlsEngine.FeedCiphertextStr(const S: string): Boolean;
var
  avail, recLen: Integer;
  outerType, innerType, alertLevel, alertDesc: Byte;
  hdr5, payload, plain: string;
  produced: Boolean;
begin
  Result := false;
  if (S = '') or FFailed or (FState = tsClosed) then
    exit;
  if FInOff > 1 then
  begin
    FInBuf := Copy(FInBuf, FInOff, Length(FInBuf) - FInOff + 1);
    FInOff := 1;
  end
  else if FInOff = 0 then
    FInOff := 1;
  FInBuf := FInBuf + S;

  produced := false;
  while not FFailed and not FPeerCloseNotify do
  begin
    avail := Length(FInBuf) - FInOff + 1;
    if avail < 5 then
      break;
    outerType := Ord(FInBuf[FInOff]);
    recLen := GetU16(FInBuf, FInOff + 3);
    if FReadCipher.Active and (outerType = TLS_CT_APPLICATION_DATA) then
    begin
      if recLen > TLS_MAX_CIPHERTEXT then
      begin
        Fail(TLS_ALERT_RECORD_OVERFLOW, 'nettls: TLSCiphertext exceeds 16640 bytes');
        break;
      end;
    end
    else if recLen > TLS_MAX_PLAINTEXT then
    begin
      Fail(TLS_ALERT_RECORD_OVERFLOW, 'nettls: TLSPlaintext exceeds 16384 bytes');
      break;
    end;
    if avail < 5 + recLen then
      break;

    hdr5 := Copy(FInBuf, FInOff, 5);
    payload := Copy(FInBuf, FInOff + 5, recLen);
    FInOff := FInOff + 5 + recLen;

    { Dummy middlebox ChangeCipherSpec allowed before peer Finished }
    if outerType = TLS_CT_CHANGE_CIPHER_SPEC then
    begin
      if (FState = tsConnected) or (payload <> #$01) then
      begin
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: invalid ChangeCipherSpec record');
        break;
      end;
      continue;
    end;

    if not FReadCipher.Active then
    begin
      if outerType = TLS_CT_HANDSHAKE then
        ProcessHandshakeBytes(payload)
      else if outerType = TLS_CT_ALERT then
      begin
        if Length(payload) <> 2 then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: malformed plaintext alert');
          break;
        end;
        alertLevel := Ord(payload[1]);
        alertDesc := Ord(payload[2]);
        if alertDesc = TLS_ALERT_CLOSE_NOTIFY then
        begin
          FPeerCloseNotify := true;
          produced := true;
        end
        else if (alertDesc = TLS_ALERT_USER_CANCELED) and (alertLevel = 1) then
          continue
        else
        begin
          FFailed := true;
          FFailAlert := alertDesc;
          FFailReason := 'nettls: peer sent alert ' + IntToStr(alertDesc);
          FState := tsFailed;
          break;
        end;
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: unexpected unencrypted record type');
    end
    else
    begin
      if outerType <> TLS_CT_APPLICATION_DATA then
      begin
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: unencrypted record after encryption started');
        break;
      end;
      if not OpenRecord(FReadCipher, hdr5, payload, innerType, plain) then
      begin
        Fail(TLS_ALERT_BAD_RECORD_MAC, 'nettls: AEAD authentication failed on TLS record');
        break;
      end;
      if Length(plain) > TLS_MAX_PLAINTEXT then
      begin
        Fail(TLS_ALERT_RECORD_OVERFLOW, 'nettls: decrypted TLSInnerPlaintext > 16384 bytes');
        break;
      end;
      if innerType = TLS_CT_APPLICATION_DATA then
      begin
        if FState <> tsConnected then
        begin
          Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: application data before Finished');
          break;
        end;
        if plain <> '' then
        begin
          FAppBuf := FAppBuf + plain;
          produced := true;
        end;
      end
      else if innerType = TLS_CT_HANDSHAKE then
        ProcessHandshakeBytes(plain)
      else if innerType = TLS_CT_ALERT then
      begin
        if Length(plain) <> 2 then
        begin
          Fail(TLS_ALERT_DECODE_ERROR, 'nettls: malformed encrypted alert');
          break;
        end;
        alertLevel := Ord(plain[1]);
        alertDesc := Ord(plain[2]);
        if alertDesc = TLS_ALERT_CLOSE_NOTIFY then
        begin
          FPeerCloseNotify := true;
          produced := true;
        end
        else if (alertDesc = TLS_ALERT_USER_CANCELED) and (alertLevel = 1) then
          continue
        else
        begin
          FFailed := true;
          FFailAlert := alertDesc;
          FFailReason := 'nettls: peer sent alert ' + IntToStr(alertDesc);
          FState := tsFailed;
          break;
        end;
      end
      else
        Fail(TLS_ALERT_UNEXPECTED_MESSAGE, 'nettls: unknown inner record content type');
    end;
  end;

  if FInOff > Length(FInBuf) then
  begin
    FInBuf := '';
    FInOff := 1;
  end;
  Result := produced;
end;

function TTlsEngine.HasOutbound: Boolean;
begin
  Result := FOutBuf <> '';
end;

function TTlsEngine.TakeOutbound: string;
begin
  Result := FOutBuf;
  FOutBuf := '';
  FKeyUpdateAnswered := false;
end;

function TTlsEngine.HasPlaintext: Boolean;
begin
  Result := FAppBuf <> '';
end;

function TTlsEngine.PeekPlaintextCount: Integer;
begin
  Result := Length(FAppBuf);
end;

function TTlsEngine.TakePlaintext(MaxBytes: Integer): string;
var
  n: Integer;
begin
  n := Length(FAppBuf);
  if (MaxBytes <= 0) or (n = 0) then
    exit('');
  if MaxBytes >= n then
  begin
    Result := FAppBuf;
    FAppBuf := '';
  end
  else
  begin
    Result := Copy(FAppBuf, 1, MaxBytes);
    FAppBuf := Copy(FAppBuf, MaxBytes + 1, n - MaxBytes);
  end;
end;

function TTlsEngine.ReadPlaintextInto(Buf: Pointer; MaxBytes: Integer): Integer;
var
  n: Integer;
begin
  n := Length(FAppBuf);
  if (MaxBytes <= 0) or (n = 0) then
    exit(0);
  if n > MaxBytes then
    n := MaxBytes;
  unsafe
  Move(FAppBuf[1], PAnsiChar(Buf)^, n);
  end;
  if n = Length(FAppBuf) then
    FAppBuf := ''
  else
    FAppBuf := Copy(FAppBuf, n + 1, Length(FAppBuf) - n);
  Result := n;
end;

procedure TTlsEngine.WritePlaintext(P: Pointer; Len: Integer);
var
  s: string;
begin
  if Len <= 0 then
    exit;
  SetLength(s, Len);
  unsafe
  Move(PAnsiChar(P)^, s[1], Len);
  end;
  WritePlaintextStr(s);
end;

procedure TTlsEngine.WritePlaintextStr(const S: string);
begin
  if S = '' then
    exit;
  if FState <> tsConnected then
    raise ETlsError.Create('nettls: cannot write application data before handshake finishes');
  if FCloseNotifySent then
    raise ETlsError.Create('nettls: cannot write application data after close_notify');
  FKeyUpdateAnswered := false;
  QueueEncryptedRecord(TLS_CT_APPLICATION_DATA, S);
end;

procedure TTlsEngine.RequestKeyUpdate(RequestPeer: Boolean);
var
  b: Byte;
  kuMsg, nextWriteSecret: string;
begin
  if FState <> tsConnected then
    raise ETlsError.Create('nettls: KeyUpdate requires an established TLS 1.3 session');
  if RequestPeer then
    b := 1
  else
    b := 0;
  kuMsg := Chr(TLS_HS_KEY_UPDATE) + PutU24(1) + Chr(b);
  QueueEncryptedRecord(TLS_CT_HANDSHAKE, kuMsg);
  nextWriteSecret := TlsHkdfExpandLabel(FHashAlg, FWriteCipher.Secret, 'traffic upd', '',
                                        HashSize(FHashAlg));
  SetupCipher(FWriteCipher, FCipherSuite, nextWriteSecret);
end;

procedure TTlsEngine.SendCloseNotify;
begin
  if FCloseNotifySent or FFailed then
    exit;
  FCloseNotifySent := true;
  if FState = tsConnected then
  begin
    QueueAlert(1, TLS_ALERT_CLOSE_NOTIFY);
    FState := tsClosed;
  end;
end;

function TTlsEngine.NoteSocketEof: Boolean;
var
  rem: Integer;
begin
  if FPeerCloseNotify then
    exit(true);
  rem := 0;
  if (FInBuf <> '') and (FInOff >= 1) and (FInOff <= Length(FInBuf)) then
    rem := Length(FInBuf) - FInOff + 1;
  if (FState <> tsConnected) and (FState <> tsClosed) then
  begin
    FFailed := true;
    if FFailReason = '' then
      FFailReason := 'nettls: peer closed connection during TLS handshake';
    FState := tsFailed;
    exit(false);
  end;
  if (rem > 0) or (FHsBuf <> '') then
  begin
    FFailed := true;
    FFailReason := 'nettls: truncated TLS record on socket close';
    FState := tsFailed;
    exit(false);
  end;
  Result := true;
end;

{ ---- TTlsStream ---- }

constructor TTlsStream.Create(Sock: TSocket; Engine: TTlsEngine; OwnsSocket: Boolean);
begin
  inherited Create;
  FSock := Sock;
  FEngine := Engine;
  FOwnsSocket := OwnsSocket;
  FLock := pas_mutex_new;
  FTurn := pas_waitq_new;
end;

destructor TTlsStream.Destroy;
begin
  if FOwnsSocket and (FSock <> InvalidSocket) then
    NetClose(FSock);
  FEngine.Free;
  FOwnsClientCfg.Free;
  pas_waitq_free(FTurn);
  pas_mutex_free(FLock);
  inherited Destroy;
end;

function TlsSockRecv(S: TSocket; Buf: Pointer; Max: Integer): LongInt;
begin
  if pas_in_task <> 0 then
    Result := NetReadIntoDirect(S, Buf, Max)
  else
    Result := Wait(NetReadInto(S, Buf, Max));
end;

procedure TlsSockSend(S: TSocket; Buf: Pointer; Len: Integer);
begin
  if pas_in_task <> 0 then
    NetSendPtrDirect(S, Buf, Len)
  else
    Wait(NetSendPtr(S, Buf, Len));
end;

{ With FLock held: sends the engine's output, one task at a time, so that
  records leave in the order they were sealed. Returns once the write number
  Mine (FSealed when it was sealed) has been sent, by this task or another.
  Mine = 0 (the reader's answers): does not wait for a task that is sending,
  which will send them too. If the reader waited, two peers whose sockets are
  full would each wait for the other to read. }
procedure TTlsStream.SendQueued(Mine: Int64);
var
  wire: string;
  upTo: Int64;
  sent: Boolean;
begin
  while true do
  begin
    if FSendFailed then
      raise ETlsError.Create('nettls: the connection failed while sending');
    if FSending then
    begin
      if FSent >= Mine then
        exit;
      FWaiting := FWaiting + 1;
      try
        pas_waitq_wait(FTurn, FLock);    { (raises if the task is cancelled) }
      finally
        FWaiting := FWaiting - 1;
      end;
      continue;
    end;
    { nobody sends: what is left goes now, unless a waiting writer will }
    if not FEngine.HasOutbound or ((FSent >= Mine) and (FWaiting > 0)) then
      exit;
    wire := FEngine.TakeOutbound;
    upTo := FSealed;
    FSending := true;
    sent := false;
    pas_mutex_unlock(FLock);
    try
      TlsSockSend(FSock, @wire[1], Length(wire));
      sent := true;
    finally
      pas_mutex_lock(FLock);
      FSending := false;
      if sent then
        FSent := upTo
      else
        FSendFailed := true;
      pas_waitq_broadcast(FTurn);
    end;
  end;
end;

procedure TTlsStream.FlushOutbound;
begin
  pas_mutex_lock(FLock);
  try
    SendQueued(0);
  finally
    pas_mutex_unlock(FLock);
  end;
end;

procedure TTlsStream.PumpOnce;
var
  buf: array[0..16383] of Byte;
  n: LongInt;
begin
  n := TlsSockRecv(FSock, @buf[0], SizeOf(buf));
  pas_mutex_lock(FLock);
  try
    if n <= 0 then
    begin
      if not FEngine.NoteSocketEof then
        raise ETlsError.Create(FEngine.FailureReason);
      FEngine.FPeerCloseNotify := true;
      exit;
    end;
    FEngine.FeedCiphertext(@buf[0], Integer(n));
    { (once sending has failed there is nothing to answer, but what the peer
      sent before can still be read) }
    if FEngine.HasOutbound and not FSendFailed then
    begin
      try
        SendQueued(0);
      except
        if not FEngine.Failed then
          raise;
      end;
    end;
  finally
    pas_mutex_unlock(FLock);
  end;
  if FEngine.Failed then
    raise ETlsError.Create(FEngine.FailureReason);
end;

procedure TTlsStream.Handshake;
begin
  if FEngine.Role = trClient then
    FEngine.StartClient;
  FlushOutbound;
  while not FEngine.HandshakeDone do
  begin
    if FEngine.Failed then
      raise ETlsError.Create(FEngine.FailureReason);
    PumpOnce;
  end;
  FlushOutbound;
end;

function TTlsStream.ReadInto(Buf: Pointer; Max: Integer): Integer;
begin
  if Max <= 0 then
    exit(0);
  if not FEngine.HandshakeDone and (FEngine.FState <> tsClosed) then
    Handshake;
  while not FEngine.HasPlaintext do
  begin
    if FEngine.Failed then
      raise ETlsError.Create(FEngine.FailureReason);
    if FEngine.PeerCloseNotify then
      exit(0);
    PumpOnce;
    if FEngine.PeerCloseNotify and not FEngine.HasPlaintext then
      exit(0);
  end;
  Result := FEngine.ReadPlaintextInto(Buf, Max);
end;

function TTlsStream.ReadSome(Max: Integer): string;
var
  n: Integer;
begin
  if Max <= 0 then
    exit('');
  SetLength(Result, Max);
  n := ReadInto(@Result[1], Max);
  SetLength(Result, n);
end;

const
  { what is encrypted before it is sent: a whole number of records }
  TLS_WRITE_BLOCK = 64 * 16384;

procedure TTlsStream.WritePtr(Buf: Pointer; Len: Integer);
var
  off, k: Integer;
begin
  if Len <= 0 then
    exit;
  if not FEngine.HandshakeDone then
    Handshake;
  off := 0;
  while off < Len do
  begin
    k := Len - off;
    if k > TLS_WRITE_BLOCK then k := TLS_WRITE_BLOCK;
    pas_mutex_lock(FLock);
    try
      if FSendFailed then
        raise ETlsError.Create('nettls: the connection failed while sending');
      unsafe
        FEngine.WritePlaintext(PAnsiChar(Buf) + off, k);
      end;
      FSealed := FSealed + 1;
      SendQueued(FSealed);
    finally
      pas_mutex_unlock(FLock);
    end;
    off := off + k;
  end;
end;

procedure TTlsStream.WriteAll(const S: string);
begin
  if S = '' then
    exit;
  WritePtr(@S[1], Length(S));
end;

procedure TTlsStream.RequestKeyUpdate(RequestPeer: Boolean);
begin
  pas_mutex_lock(FLock);
  try
    FEngine.RequestKeyUpdate(RequestPeer);
    FSealed := FSealed + 1;
    SendQueued(FSealed);
  finally
    pas_mutex_unlock(FLock);
  end;
end;

procedure TTlsStream.CloseNotify;
begin
  if FEngine = nil then
    exit;
  try
    pas_mutex_lock(FLock);
    try
      FEngine.SendCloseNotify;
      FSealed := FSealed + 1;
      SendQueued(FSealed);
    finally
      pas_mutex_unlock(FLock);
    end;
  except
    { Peer may already have closed the TCP socket }
  end;
end;

function TTlsStream.PeerCert: TX509Cert;
begin
  Result := FEngine.PeerCert;
end;

function TTlsStream.ServerName: string;
  requires FEngine <> nil;
begin
  Result := FEngine.ServerName;
end;

function TTlsStream.Alpn: string;
  requires FEngine <> nil;
begin
  Result := FEngine.NegotiatedAlpn;
end;

function TTlsStream.CipherSuite: Word;
  requires FEngine <> nil;
begin
  Result := FEngine.CipherSuite;
end;

function TTlsStream.NegotiatedGroup: Word;
  requires FEngine <> nil;
begin
  Result := FEngine.NegotiatedGroup;
end;

{ ---- Async & Direct connection entry points ---- }

function TlsConnectSocket(Sock: TSocket; const ServerName: string;
                          Config: TTlsClientConfig;
                          OwnsSocket: Boolean): async TTlsStream;
var
  eng: TTlsEngine;
  st: TTlsStream;
begin
  eng := TTlsEngine.CreateClient(ServerName, Config);
  st := TTlsStream.Create(Sock, eng, OwnsSocket);
  try
    st.Handshake;
    Result := st;
  except
    st.Free;
    raise;
  end;
end;

function TlsConnect(const Host: string; Port: Integer;
                    Config: TTlsClientConfig): async TTlsStream;
var
  sock: TSocket;
begin
  sock := await NetConnect(Host, Port);
  NetSetNoDelay(sock);
  Result := await TlsConnectSocket(sock, Host, Config, true);
end;

function TlsAcceptDirect(Sock: TSocket; Config: TTlsServerConfig;
                         OwnsSocket: Boolean): TTlsStream;
var
  eng: TTlsEngine;
  st: TTlsStream;
begin
  eng := TTlsEngine.CreateServer(Config);
  st := TTlsStream.Create(Sock, eng, OwnsSocket);
  try
    st.Handshake;
    Result := st;
  except
    st.Free;
    raise;
  end;
end;

function TlsAccept(Sock: TSocket; Config: TTlsServerConfig;
                   OwnsSocket: Boolean): async TTlsStream;
begin
  Result := TlsAcceptDirect(Sock, Config, OwnsSocket);
end;

{ ---- TTlsLoopCodec & TlsEnableLoop ---- }

constructor TTlsLoopCodec.Create(Config: TTlsServerConfig);
begin
  inherited Create;
  FEngine := TTlsEngine.CreateServer(Config);
end;

destructor TTlsLoopCodec.Destroy;
begin
  FEngine.Free;
  inherited Destroy;
end;

procedure TTlsLoopCodec.FlushToConn(C: TLoopConn);
var
  wire: string;
begin
  if not FEngine.HasOutbound then
    exit;
  wire := FEngine.TakeOutbound;
  if wire <> '' then
  begin
    C.WriteRaw(@wire[1], Length(wire));
  end;
end;

function TTlsLoopCodec.OnRecv(C: TLoopConn; P: Pointer; N: Integer): Boolean;
var
  plain: string;
begin
  Result := false;
  if N = 0 then
  begin
    if not FEngine.NoteSocketEof then
    begin
      C.Abort;
      exit(false);
    end;
    Result := FEngine.HandshakeDone or (FEngine.FState = tsClosed);
    exit;
  end;
  FEngine.FeedCiphertext(P, N);
  FlushToConn(C);
  if FEngine.Failed then
  begin
    if C.OutPending > 0 then
      C.Close
    else
      C.Abort;
    exit(false);
  end;
  if FEngine.HasPlaintext then
  begin
    plain := FEngine.TakePlaintext;
    if plain <> '' then
    begin
      C.AppendInput(@plain[1], Length(plain));
      Result := true;
    end;
  end;
  if FEngine.PeerCloseNotify then
  begin
    C.MarkPeerClosed;
    Result := true;
  end;
end;

procedure TTlsLoopCodec.OnSend(C: TLoopConn; P: Pointer; N: Integer);
var
  off, k: Integer;
begin
  if (N <= 0) or FEngine.Failed then
    exit;
  if not FEngine.HandshakeDone then
  begin
    C.Abort;
    exit;
  end;
  { in blocks: the records of a big answer do not fit in one string }
  off := 0;
  while (off < N) and not C.Closing do
  begin
    k := N - off;
    if k > TLS_WRITE_BLOCK then k := TLS_WRITE_BLOCK;
    unsafe
      FEngine.WritePlaintext(PAnsiChar(P) + off, k);
    end;
    FlushToConn(C);
    off := off + k;
  end;
end;

procedure TTlsLoopCodec.OnClosing(C: TLoopConn);
begin
  if FEngine.HandshakeDone and not FEngine.Failed then
  begin
    FEngine.SendCloseNotify;
    FlushToConn(C);
  end;
end;

type
  TTlsLoopCodecFactory = class
    Config: TTlsServerConfig;
    function Make(C: TLoopConn): TLoopCodec;
  end;

function TTlsLoopCodecFactory.Make(C: TLoopConn): TLoopCodec;
begin
  if C = nil then ;
  Result := TTlsLoopCodec.Create(Config);
end;

procedure TlsEnableLoop(Server: TNetLoopServer; Config: TTlsServerConfig);
var
  f: TTlsLoopCodecFactory;
begin
  if (Server = nil) or (Config = nil) then
    raise ETlsError.Create('nettls: TlsEnableLoop requires Server and Config');
  f := TTlsLoopCodecFactory.Create;
  f.Config := Config;
  Server.MakeCodec := function(C: TLoopConn): TLoopCodec => f.Make(C);
end;

initialization
  GSystemRoots := nil;
  GSystemRootsMutex := pas_mutex_new;
{$ENDIF}
end.
