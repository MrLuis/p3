{ Public-key primitives in unit crypto: X25519 (RFC 7748), Ed25519 (RFC 8032),
  NIST P-256 ECDH & deterministic RFC 6979 ECDSA, NIST P-384 ECDSA verify,
  and 2048-bit RSA PKCS#1 v1.5 & RSASSA-PSS verify/sign against RFC vectors
  and Python's cryptography (OpenSSL), plus negative/tamper checks.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/crypto-pubkey.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/crypto-pubkey.expected
}
{$H+}
program cryptopubkey;
uses hashes, crypto;

function Unhex(const s: string): string;
var
  r: string;
begin
  if not HexDecode(s, r) then
    r := '';
  Unhex := r;
end;

function Pat(n, mul: longint): string;
var
  r: string;
  i: longint;
begin
  SetLength(r, n);
  for i := 1 to n do
    r[i] := chr(((i - 1) * mul + 7) and 255);
  Pat := r;
end;

function Flip(const s: string; at: longint): string;
var
  r: string;
begin
  r := s;
  r[at] := chr(ord(r[at]) xor 1);
  Flip := r;
end;

var
  bad: longint;
  aPriv, bPriv, aPub, bPub, sh1, sh2: string;
  seed, pub, sig, msg, rawSig, derSig: string;
  rsaN, rsaE, rsaD, rsaMsg, s256, s384, s512, sZero: string;
begin
  bad := 0;

  { 1. X25519 (RFC 7748) }
  aPriv := Unhex('77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a');
  bPriv := Unhex('5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb');
  aPub := X25519PublicKey(aPriv);
  bPub := X25519PublicKey(bPriv);
  writeln('x25519 alice ', StrToHex(aPub));
  writeln('x25519 bob ', StrToHex(bPub));
  if not X25519Shared(aPriv, bPub, sh1) then bad := bad + 1;
  if not X25519Shared(bPriv, aPub, sh2) then bad := bad + 1;
  if sh1 <> sh2 then bad := bad + 1;
  writeln('x25519 shared ', StrToHex(sh1));

  if not X25519Shared(Unhex('a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4'), Unhex('e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c'), sh1) then bad := bad + 1;
  writeln('x25519 vec1 ', StrToHex(sh1));
  if not X25519Shared(Unhex('4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d'), Unhex('e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493'), sh1) then bad := bad + 1;
  writeln('x25519 vec2 ', StrToHex(sh1));

  { Low-order points (0, 1, order-8 point) must return false and empty shared }
  if X25519Shared(aPriv, Unhex('0000000000000000000000000000000000000000000000000000000000000000'), sh1) or (sh1 <> '') then
    bad := bad + 1;
  if X25519Shared(aPriv, Unhex('0100000000000000000000000000000000000000000000000000000000000000'), sh1) or (sh1 <> '') then
    bad := bad + 1;
  if X25519Shared(aPriv, Unhex('e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800'), sh1) or (sh1 <> '') then
    bad := bad + 1;

  { 2. Ed25519 (RFC 8032) }
  seed := Unhex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60');
  msg := '';
  pub := Ed25519PublicKey(seed);
  sig := Ed25519Sign(seed, msg);
  writeln('ed25519 0 pub ', StrToHex(pub));
  writeln('ed25519 0 sig ', StrToHex(sig));
  if not Ed25519Verify(pub, msg, sig) then bad := bad + 1;
  if Ed25519Verify(pub, 'x', sig) then bad := bad + 1;
  if Ed25519Verify(pub, msg, Flip(sig, 1)) then bad := bad + 1;
  if Ed25519Verify(pub, msg, Flip(sig, 64)) then bad := bad + 1;
  if Ed25519Verify(Flip(pub, 1), msg, sig) then bad := bad + 1;
  { S = L (non-canonical) must be rejected }
  if Ed25519Verify(pub, msg, Copy(sig, 1, 32) + Unhex('edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010')) then
    bad := bad + 1;

  seed := Unhex('4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb');
  msg := Unhex('72');
  pub := Ed25519PublicKey(seed);
  sig := Ed25519Sign(seed, msg);
  writeln('ed25519 1 pub ', StrToHex(pub));
  writeln('ed25519 1 sig ', StrToHex(sig));
  if not Ed25519Verify(pub, msg, sig) then bad := bad + 1;
  if Ed25519Verify(pub, Flip(msg, 1), sig) then bad := bad + 1;

  seed := Unhex('c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7');
  msg := Unhex('af82');
  pub := Ed25519PublicKey(seed);
  sig := Ed25519Sign(seed, msg);
  writeln('ed25519 2 pub ', StrToHex(pub));
  writeln('ed25519 2 sig ', StrToHex(sig));
  if not Ed25519Verify(pub, msg, sig) then bad := bad + 1;

  seed := Unhex('833fe62409237b9d62ec77587520911e9a759cec1d19755b7da901b96dca3d42');
  msg := Pat(200, 13);
  pub := Ed25519PublicKey(seed);
  sig := Ed25519Sign(seed, msg);
  writeln('ed25519 3 pub ', StrToHex(pub));
  writeln('ed25519 3 sig ', StrToHex(sig));
  if not Ed25519Verify(pub, msg, sig) then bad := bad + 1;
  if Ed25519Verify(pub, Flip(msg, 200), sig) then bad := bad + 1;

  { 3. NIST P-256 ECDH & ECDSA (RFC 6979) }
  aPriv := Unhex('c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721');
  bPriv := Unhex('7d7dc5f71eb29ddaf80d6214632eeae03d9058af1fb6d22ed80badb62bc1a534');
  aPub := P256PublicKey(aPriv);
  bPub := P256PublicKey(bPriv);
  writeln('p256 pk1 ', StrToHex(aPub));
  writeln('p256 pk2 ', StrToHex(bPub));
  if not P256Shared(aPriv, bPub, sh1) then bad := bad + 1;
  if not P256Shared(bPriv, aPub, sh2) then bad := bad + 1;
  if sh1 <> sh2 then bad := bad + 1;
  writeln('p256 shared ', StrToHex(sh1));
  { Off-curve point (flipping Y) must be rejected }
  if P256Shared(aPriv, Flip(bPub, 65), sh1) or (sh1 <> '') then bad := bad + 1;

  derSig := EcdsaP256Sign(aPriv, HashBytes(haSha256, 'sample'));
  writeln('p256 rfc6979 sample ', StrToHex(derSig));
  if not EcdsaP256Verify(aPub, HashBytes(haSha256, 'sample'), derSig) then bad := bad + 1;
  if EcdsaP256Verify(aPub, HashBytes(haSha256, 'samplf'), derSig) then bad := bad + 1;
  if EcdsaP256Verify(bPub, HashBytes(haSha256, 'sample'), derSig) then bad := bad + 1;
  if EcdsaP256Verify(aPub, HashBytes(haSha256, 'sample'), Flip(derSig, length(derSig))) then bad := bad + 1;
  if EcdsaP256Verify(aPub, HashBytes(haSha256, 'sample'), derSig + #0) then bad := bad + 1;
  if not EcdsaDerToRaw(derSig, 32, rawSig) then bad := bad + 1;
  if EcdsaRawToDer(rawSig) <> derSig then bad := bad + 1;

  derSig := EcdsaP256Sign(aPriv, HashBytes(haSha256, 'test'));
  writeln('p256 rfc6979 test ', StrToHex(derSig));
  if not EcdsaP256Verify(aPub, HashBytes(haSha256, 'test'), derSig) then bad := bad + 1;

  { Verify OpenSSL/cryptography-generated P-256 signature }
  derSig := Unhex(
      '30440220472e9d47b9793a53a174cbb1120d076b3c74a0c7993c04deb0d57dd3' +
      '593a11f102205424e3806522822fa5ccbda907b4c080589c85a5897e1de089a4' +
      'db140fa97480');
  if not EcdsaP256Verify(bPub, HashBytes(haSha256, 'TLS 1.3 server CertificateVerify test'), derSig) then
    bad := bad + 1;

  { 4. NIST P-384 }
  aPriv := Unhex(
      '6b9d3dad2e1b8c1c05b19875b6659f4de23c3b667bf297ba9aa47740787137d8' +
      '96d5724e4c70a825f872c9ea60d2edf5');
  aPub := P384PublicKey(aPriv);
  writeln('p384 pk ', StrToHex(aPub));
  derSig := Unhex(
      '3065023050c5be9dd62eda8d7a67f4ebc081a528ca90c84a920c0299b7629145' +
      '60e8d07718c32b9199b0f99b182217da46e22abc023100b18180f38d9a907b53' +
      'cae8a523ded3fe2f4df429e82c8c5ab16121bfe5e0ec133ac8f0cc9c71ae582a' +
      'caf0a2ae50bbd8');
  if not EcdsaP384Verify(aPub, HashBytes(haSha384, 'P-384 certificate chain signature 1'), derSig) then
    bad := bad + 1;
  if EcdsaP384Verify(aPub, HashBytes(haSha384, 'P-384 certificate chain signature 2'), derSig) then
    bad := bad + 1;
  if EcdsaP384Verify(aPub, HashBytes(haSha384, 'P-384 certificate chain signature 1'), Flip(derSig, 10)) then
    bad := bad + 1;
  derSig := Unhex(
      '3066023100a17444e19bd664dff1b84d22b18c935eab0999dc5d70bd13312080' +
      '814fdee38384ff101d760652958b2b7b2b33d6d584023100a1e4ee86752af523' +
      'ccfc7441eb1e3362b1a5473aa6d5d206e2ddb8a3a7af3a19c676b60342cda92a' +
      'ac525b8374fdecd2');
  if not EcdsaP384Verify(aPub, HashBytes(haSha384, ''), derSig) then
    bad := bad + 1;

  { 5. RSA 2048-bit PKCS#1 v1.5 and RSASSA-PSS }
  rsaN := Unhex(
      'ea1da1fbf60125d106f1b96fb6ccdc0b0a88d7f99953704832bcf6a410cf549c' +
      '3f235d2d327d1cab8f221143d745ad1d38d749e8ffa84c275823df6662a154e8' +
      '32fad9c11b8920cf27008a2dff573447db78e4923adfd09a722ae47710782314' +
      'b510add3a786cbb7a52f1d3d633582f369fcf6b9e6894c5146619a3fbfb4e91d' +
      '6ac0516a508e15a644ab2da296b1db9909bd87ca536da9b37245a64d8b523f3d' +
      '3eea1472b7b0bde5f0210cc1124b9bd4ea34d95144f9ba7a8d4471aca4cb6650' +
      '765854fcbbdc4316fdd0856bb409e104b61d44216c1b8356531bcd3a81c3e8c4' +
      'c24d145ebf4dd6ab2a322c9b45f012b02bc36a92b2c0e6c576ec1787a0db59ed');
  rsaE := Unhex('010001');
  rsaD := Unhex(
      '26e4a05df2daf2f4dc51f90c0192dbf56b9d1b4028842f9196f844833215b789' +
      '338604fb36b9893349169046b4732b54c0f6271db1a73c6b86dd82c60819a438' +
      'e50b3e74b1c5e0b0f95a421a6d2288196df1120be702faad45cd31624456a901' +
      '4e2944af7653d2f121dc875f84e5456979d0a00e77299507a5891e6e7bc32abc' +
      'ba792c95033e68a23cf5bd8d0e4ff01bdcf6a96a8597b896918b8ef192bfd2bb' +
      'e703acf3577ce33ab14be775eafc3c3ce3349212111f4f7b16b142cb89d3a0ce' +
      '922f9f6991ab47569c2148a4606c789ec8071a021871b823b062659bfbf203b2' +
      'c5d03c1124d2764e8efed577c0142f8f77ea13ecb7c4e58fd52e3a7e2a4ccd83');
  rsaMsg := 'RSA 2048 TLS 1.3 PKCS1 and PSS verification payload!';

  s256 := Unhex(
      'e7cf94db20f430226da1760f9454e0234d7c22418ee6f1886b9836ce76629d4a' +
      'fe7134f808465483c59e1efa1c0214165cbc029567161b486e35e55f8496e1c7' +
      '91993b9089dae63cba9cc5005f822fbbd6cbce6384ed035747eea60f82a650fb' +
      'fe4dc411829a412212360cc13a398f558dbdb44543c9fec6c40beaf576a90c7d' +
      '41f675f2cfc13e9778c6eca4ab4c31889a30ae15d87db58f9613d68d1d817987' +
      'd5aab04d4fcababaa44326a55af087f0784342f43eebde4d8d4b5b9b74259161' +
      'f2b9e13fd7f84663c9d3b2a8d8655f2a8ec347b6fa31a49ad5bdb15dbb102e16' +
      '79df4cb8089ca7dd57b13faf5d966be44be02c60c196422c751743cd7569b16b');
  s384 := Unhex(
      '5ca9735ff29cf2ba27a64ed9bfc1ac7e70d21689fb1d6baf189e2dfc9cf5cbee' +
      'c0dc0f75f555ea7aa86792d9e284ee5248b69d2be947655620488922fbd3776a' +
      '2578e704e46eb56033699c4d4444e2cbad3e84e278a2f248da32ccaa4a08160d' +
      '8fec6ef1aa34f2cb2bb7f6b574f266213d693048f3c9df76d6c9e2624683c7db' +
      'f0c329cd21278eed0a580467f5cc9d877401dc95586392263cc6e0b957666e56' +
      '64a1c703f7d8274a0b80dc59060faef6805fdf7cc31e193b4388f13896032366' +
      'd0749dad00d440b897c4350d229798dc41437df2d5315331610aa5166c20b837' +
      'cdc7fb427b2295eacdc81bb721d822058180fbfaaae5b411bd9cecf4e72105e4');
  s512 := Unhex(
      '5dd4ac5da94a014e62e1f8d32cee340c5a26dc670611b732595eafc1ba819e51' +
      'fae26878d5d940291b5c7e9e098b904fdd8c4b8258ca416d98bcdfae76dc2011' +
      'ab002c7e1ef264e83abdd0956bbb1625111be8f91dcee542f652524d1c9c2228' +
      '892dda6c5bdd184620e34a85a2939ab91908d76814d70744db83d551a8c5c46d' +
      '4e44989cef2305f59cfc9697afd5afcfb0502e424430114f88292fcd462f074e' +
      'b395346e9de642b261afac6ef38517982d118708f991d375288876ecc30a6572' +
      '524c4248605e045c0b1ec98127f1fd3c49fb4077b0eb2d24fc6cb3fc2c94466f' +
      'dc8d56dfd448b3afa5500bcd774665ac8591ed898047f8ddebd691ea683619bf');
  if not RsaVerifyPkcs1(haSha256, rsaN, rsaE, rsaMsg, s256) then bad := bad + 1;
  if not RsaVerifyPkcs1(haSha384, rsaN, rsaE, rsaMsg, s384) then bad := bad + 1;
  if not RsaVerifyPkcs1(haSha512, rsaN, rsaE, rsaMsg, s512) then bad := bad + 1;
  if RsaVerifyPkcs1(haSha384, rsaN, rsaE, rsaMsg, s256) then bad := bad + 1;
  if RsaVerifyPkcs1(haSha256, rsaN, rsaE, rsaMsg + '!', s256) then bad := bad + 1;
  if RsaVerifyPkcs1(haSha256, rsaN, rsaE, rsaMsg, Flip(s256, 256)) then bad := bad + 1;

  s256 := Unhex(
      'd9791c19f64f1624c621a06344722ec25d38fae893651717356c140d5be0fc8a' +
      'ad3d130034269a93bc9acc8acbbc6e9f7ba5556746845a722b15d8dc76ef9f60' +
      '2f4ed6469c2d1a6e30d87b00ff939794aa9cf9800be01a974650bf0f12828d07' +
      '370a684a4ec6a5e48891a9a3724e7118ca3d2e623b04492c68137fc320d5b900' +
      'fccbd56831a7d613bab939e0e1e794694686ad9e74bdc44b6467a7968d0641eb' +
      'd28ec028047a3527f7f4d05ededb8500b70e5ebdd650dcc23f81ba1553120440' +
      '835d1b5ad80d9c72c1bc75ed429864cfd64931ad7189624735c5bb10ab70ef85' +
      '3042ddbdc2b5701c151c599b60e4d582f168c74af9aa1ed1744b2d7ed8c4f27f');
  s384 := Unhex(
      '2f4f75f84ef4e28960f64f50b1c111a2b9518c5fb423458d687012b8211f0b57' +
      '6c9eb21a576c1cc8d3b7fff8c8689094a72192df401addeb5268193cdff5dfba' +
      'a4b3bfd75aba8a241c344ff077dad9a8945f85171b2fb6461b0eddee399841c7' +
      '3fa2e33167396edafa29102c13c154da112a01a6320e119e008ef4561b65a2c3' +
      '970ff26eb6e7e8083a3ad0f16808ab6273506cf14248b124222f17b71b47050e' +
      '478e7125e58c949a5bd3e1251587865bdaa6263987e599a400b6cb2c705aeba3' +
      '6fd01ba164e7994a1d45dcbeccc827a1fa0287c57aeabdfe2fec4c6bb592abc4' +
      '8345d8089734b8b85a2f478aa789ef05916301f59106e5545c569e0b82bc3f19');
  s512 := Unhex(
      'c860e63aec52179a38b13e134fc69f7d4f1be24f776fd01909b73ba9edbaa681' +
      '5ca96c6a70a854a262cc006a8aeb21ee714980b0161f9006ea6ca07be9f7d69d' +
      'fb14927a4268dcdf8a3f1a59f263e768923db8b35dd0bc380b3d61bf6c2fe500' +
      '7f73dae0b34b11fac41168a40747e5e8364154d930403a59c09408698ddd2ca8' +
      '31c05ae947575284305f8d747939520b8d931b69f82633944139daf7d5ce55b5' +
      '7384b8b4add7a5b4bba5492c55023c28ee059487c5e5eba3f0e88594ffe22f9d' +
      '5e9a08f7efbce21a6a5a3f86312c6c25f15b6fffd08746680c910ea2d6a7d647' +
      '33778965607c4afd8285201b0b091d6cd54269553cbc906f9df4867e26e9eda8');
  sZero := Unhex(
      '5742a9ffa58a180c2ca3ecb50ebd041275817aa897283beca6ad476be93cb1e9' +
      '3b521fa33c3f51f8cb4c1b5503b58263acbe825c1817ce0812ed1f5f67a29c52' +
      'a5ab4d1ecce00882924881a29aad10171797e345c3958c1818ae4ceaa103ee92' +
      '02d2fcd087066e9dc119f7f753b502bd153bca82090f91b0686e91fd464ad624' +
      '7a53746d838cf13650ef8c68fc189f4990deac8a33190c0f136a8570e447cc06' +
      '98a07d77ddb17a96f5aebdc5f608eaa8179ac734d1591324f4e601ae23f851f0' +
      '99d0eebd251dc7da84a13dcc3fa54d556534ccfada341506e640a40590d92ef4' +
      '70e608088f4c0084fc22fbd2110866030f521a0080d32ac2ab613e001d1ea81e');
  if not RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg, s256, -1) then bad := bad + 1;
  if not RsaVerifyPss(haSha384, rsaN, rsaE, rsaMsg, s384, -1) then bad := bad + 1;
  if not RsaVerifyPss(haSha512, rsaN, rsaE, rsaMsg, s512, -1) then bad := bad + 1;
  if not RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg, sZero, 0) then bad := bad + 1;
  if RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg, sZero, -1) then bad := bad + 1;
  if RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg + '!', s256, -1) then bad := bad + 1;
  if RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg, Flip(s256, 128), -1) then bad := bad + 1;

  { Round-trip RsaSignPss -> RsaVerifyPss }
  sig := RsaSignPss(haSha256, rsaN, rsaD, rsaMsg);
  if not RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg, sig, -1) then bad := bad + 1;
  if RsaVerifyPss(haSha256, rsaN, rsaE, rsaMsg, Flip(sig, 1), -1) then bad := bad + 1;
  sig := RsaSignPss(haSha384, rsaN, rsaD, rsaMsg);
  if not RsaVerifyPss(haSha384, rsaN, rsaE, rsaMsg, sig, -1) then bad := bad + 1;
  sig := RsaSignPss(haSha512, rsaN, rsaD, rsaMsg);
  if not RsaVerifyPss(haSha512, rsaN, rsaE, rsaMsg, sig, -1) then bad := bad + 1;

  writeln('bad ', bad);
end.
