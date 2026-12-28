// Sizes that the crypto unit did not limit: a raw ECDSA signature too long for the
// lengths EcdsaRawToDer writes gave a malformed DER value, and a private exponent longer
// than any modulus was read past the end of its array.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
program cryptolimits;
{$H+}
uses sysutils, hashes, crypto;

var
  Raw, Der, Back, Modulus, Exponent: ansistring;
  I: Integer;

begin
  SetLength(Raw, 248);
  for I := 1 to 248 do
    Raw[I] := #$FF;
  Der := EcdsaRawToDer(Raw);
  WriteLn(Length(Der), ' ', EcdsaDerToRaw(Der, 124, Back), ' ', Back = Raw);
  // CHECK: 257 TRUE TRUE
  Raw := Raw + #1#1;
  try
    WriteLn(Length(EcdsaRawToDer(Raw)));
  except
    on E: Exception do
      WriteLn(E.Message);
  end;
  // CHECK-NEXT: ECDSA: the raw signature is too long

  SetLength(Modulus, 128);
  for I := 1 to 128 do
    Modulus[I] := #$C1;
  SetLength(Exponent, 4000);
  for I := 1 to 4000 do
    Exponent[I] := #$FF;
  try
    WriteLn(Length(RsaSignPss(haSha256, Modulus, Exponent, 'x')));
  except
    on E: Exception do
      WriteLn(E.Message);
  end;
  // CHECK-NEXT: RSA-PSS: invalid modulus or private exponent

  // A salt length near maxint is refused, not added to the size of the hash.
  WriteLn(RsaVerifyPss(haSha256, Modulus, #3, 'x', Copy(Exponent, 1, 1) + Copy(Modulus, 1, 127), MaxInt));
  // CHECK-NEXT: FALSE
end.
