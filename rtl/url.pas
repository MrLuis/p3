{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Standalone URL parsing, formatting, percent-encoding/decoding,
  query string helpers, and RFC 3986 relative URL resolution.

  Needs --mode=objfpc. }
unit url;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses url_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  EUrlError = class(Exception);

  TUrlParam = record
    Key: string;
    Value: string;
  end;

  TUrlParamArray = array of TUrlParam;

  TUrl = record
    Scheme: string;
    UserInfo: string;
    Host: string;
    Port: Integer; { 0 if omitted }
    Path: string;
    Query: string;
    Fragment: string;
  end;

function UrlParse(const Raw: string): TUrl;
function UrlFormat(const U: TUrl): string;
function UrlResolve(const BaseUrl, Relative: string): string;
function UrlEncode(const S: string; FormPlus: Boolean = False): string;
function UrlDecode(const S: string; FormPlus: Boolean = False): string;
function UrlParseQuery(const Query: string): TUrlParamArray;
function UrlBuildQuery(const Params: array of TUrlParam): string;
function UrlGetQueryParam(const Query, Key: string; out Value: string): Boolean;
function UP(const Key, Value: string): TUrlParam;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function UP(const Key, Value: string): TUrlParam;
begin
  Result.Key := Key;
  Result.Value := Value;
end;

function HexVal(C: Char): Integer;
begin
  if (C >= '0') and (C <= '9') then
    Result := Ord(C) - Ord('0')
  else if (C >= 'A') and (C <= 'F') then
    Result := Ord(C) - Ord('A') + 10
  else if (C >= 'a') and (C <= 'f') then
    Result := Ord(C) - Ord('a') + 10
  else
    Result := -1;
end;

function IsUnreserved(C: Char): Boolean;
begin
  Result := ((C >= 'A') and (C <= 'Z')) or
            ((C >= 'a') and (C <= 'z')) or
            ((C >= '0') and (C <= '9')) or
            (C = '-') or (C = '_') or (C = '.') or (C = '~');
end;

function UrlEncode(const S: string; FormPlus: Boolean): string;
const
  HexChars: string = '0123456789ABCDEF';
var
  I, B: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if IsUnreserved(C) then
      Result := Result + C
    else if FormPlus and (C = ' ') then
      Result := Result + '+'
    else
    begin
      B := Ord(C);
      Result := Result + '%' + HexChars[(B shr 4) + 1] + HexChars[(B and 15) + 1];
    end;
  end;
end;

function UrlDecode(const S: string; FormPlus: Boolean): string;
var
  I, Hi, Lo: Integer;
  C: Char;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    C := S[I];
    if (C = '%') and (I + 2 <= Length(S)) then
    begin
      Hi := HexVal(S[I + 1]);
      Lo := HexVal(S[I + 2]);
      if (Hi >= 0) and (Lo >= 0) then
      begin
        Result := Result + Chr((Hi shl 4) or Lo);
        Inc(I, 3);
        continue;
      end;
    end
    else if FormPlus and (C = '+') then
    begin
      Result := Result + ' ';
      Inc(I);
      continue;
    end;
    Result := Result + C;
    Inc(I);
  end;
end;

function UrlParse(const Raw: string): TUrl;
var
  S, Auth, HostPort, PortStr: string;
  P, SlashPos, AtPos, ColonPos, CloseBr: Integer;
  PortVal: Integer;
begin
  Result.Scheme := '';
  Result.UserInfo := '';
  Result.Host := '';
  Result.Port := 0;
  Result.Path := '';
  Result.Query := '';
  Result.Fragment := '';

  S := Raw;

  { Fragment }
  P := Pos('#', S);
  if P > 0 then
  begin
    Result.Fragment := Copy(S, P + 1, Length(S));
    S := Copy(S, 1, P - 1);
  end;

  { Query }
  P := Pos('?', S);
  if P > 0 then
  begin
    Result.Query := Copy(S, P + 1, Length(S));
    S := Copy(S, 1, P - 1);
  end;

  { Scheme }
  P := Pos('://', S);
  if P > 0 then
  begin
    Result.Scheme := LowerCase(Copy(S, 1, P - 1));
    S := Copy(S, P + 3, Length(S));

    { Authority }
    SlashPos := Pos('/', S);
    if SlashPos > 0 then
    begin
      Auth := Copy(S, 1, SlashPos - 1);
      Result.Path := Copy(S, SlashPos, Length(S));
    end
    else
    begin
      Auth := S;
      Result.Path := '';
    end;

    AtPos := LastDelimiter('@', Auth);
    if AtPos > 0 then
    begin
      Result.UserInfo := Copy(Auth, 1, AtPos - 1);
      HostPort := Copy(Auth, AtPos + 1, Length(Auth));
    end
    else
      HostPort := Auth;

    if (Length(HostPort) > 0) and (HostPort[1] = '[') then
    begin
      CloseBr := Pos(']', HostPort);
      if CloseBr = 0 then
        raise EUrlError.Create('unterminated IPv6 host in URL');
      Result.Host := Copy(HostPort, 1, CloseBr);
      if (CloseBr + 1 <= Length(HostPort)) and (HostPort[CloseBr + 1] = ':') then
      begin
        PortStr := Copy(HostPort, CloseBr + 2, Length(HostPort));
        if not TryStrToInt(PortStr, PortVal) or (PortVal < 0) or (PortVal > 65535) then
          raise EUrlError.Create('invalid port in URL: ' + PortStr);
        Result.Port := PortVal;
      end;
    end
    else
    begin
      ColonPos := LastDelimiter(':', HostPort);
      if ColonPos > 0 then
      begin
        Result.Host := LowerCase(Copy(HostPort, 1, ColonPos - 1));
        PortStr := Copy(HostPort, ColonPos + 1, Length(HostPort));
        if PortStr <> '' then
        begin
          if not TryStrToInt(PortStr, PortVal) or (PortVal < 0) or (PortVal > 65535) then
            raise EUrlError.Create('invalid port in URL: ' + PortStr);
          Result.Port := PortVal;
        end;
      end
      else
        Result.Host := LowerCase(HostPort);
    end;
  end
  else
  begin
    { Relative URL or scheme-less path }
    Result.Path := S;
  end;
end;

function UrlFormat(const U: TUrl): string;
begin
  Result := '';
  if U.Scheme <> '' then
  begin
    Result := U.Scheme + '://';
    if U.UserInfo <> '' then
      Result := Result + U.UserInfo + '@';
    Result := Result + U.Host;
    if U.Port > 0 then
      Result := Result + ':' + IntToStr(U.Port);
  end;
  Result := Result + U.Path;
  if U.Query <> '' then
    Result := Result + '?' + U.Query;
  if U.Fragment <> '' then
    Result := Result + '#' + U.Fragment;
end;

function RemoveDotSegments(const Path: string): string;
var
  Parts: array of string;
  Count, I, J, Len: Integer;
  Seg: string;
  LeadingSlash, TrailingSlash: Boolean;
begin
  if Path = '' then
    exit('');
  LeadingSlash := Path[1] = '/';
  TrailingSlash := Path[Length(Path)] = '/';
  Len := Length(Path);
  SetLength(Parts, 0);
  Count := 0;
  I := 1;
  while I <= Len do
  begin
    while (I <= Len) and (Path[I] = '/') do
      Inc(I);
    if I > Len then
      break;
    J := I;
    while (J <= Len) and (Path[J] <> '/') do
      Inc(J);
    Seg := Copy(Path, I, J - I);
    I := J;
    if Seg = '.' then
      continue
    else if Seg = '..' then
    begin
      if Count > 0 then
      begin
        Dec(Count);
        SetLength(Parts, Count);
      end;
    end
    else
    begin
      SetLength(Parts, Count + 1);
      Parts[Count] := Seg;
      Inc(Count);
    end;
  end;
  Result := '';
  if LeadingSlash then
    Result := '/';
  for I := 0 to Count - 1 do
  begin
    if I > 0 then
      Result := Result + '/';
    Result := Result + Parts[I];
  end;
  if TrailingSlash and (Length(Result) > 0) and (Result[Length(Result)] <> '/') then
    Result := Result + '/';
end;

function UrlResolve(const BaseUrl, Relative: string): string;
var
  B, R, OutU: TUrl;
  LastSlash: Integer;
begin
  R := UrlParse(Relative);
  if R.Scheme <> '' then
  begin
    R.Path := RemoveDotSegments(R.Path);
    exit(UrlFormat(R));
  end;
  B := UrlParse(BaseUrl);
  OutU := B;
  OutU.Fragment := R.Fragment;
  if R.Path = '' then
  begin
    if R.Query <> '' then
      OutU.Query := R.Query;
  end
  else
  begin
    OutU.Query := R.Query;
    if R.Path[1] = '/' then
      OutU.Path := RemoveDotSegments(R.Path)
    else
    begin
      LastSlash := LastDelimiter('/', B.Path);
      if LastSlash > 0 then
        OutU.Path := RemoveDotSegments(Copy(B.Path, 1, LastSlash) + R.Path)
      else
        OutU.Path := RemoveDotSegments('/' + R.Path);
    end;
  end;
  Result := UrlFormat(OutU);
end;

function UrlParseQuery(const Query: string): TUrlParamArray;
var
  Q, Part: string;
  StartPos, AmpPos, EqPos, Count: Integer;
begin
  SetLength(Result, 0);
  Q := Query;
  if (Length(Q) > 0) and (Q[1] = '?') then
    Q := Copy(Q, 2, Length(Q));
  if Q = '' then
    exit;
  Count := 0;
  StartPos := 1;
  while StartPos <= Length(Q) do
  begin
    AmpPos := StartPos;
    while (AmpPos <= Length(Q)) and (Q[AmpPos] <> '&') do
      Inc(AmpPos);
    Part := Copy(Q, StartPos, AmpPos - StartPos);
    StartPos := AmpPos + 1;
    if Part = '' then
      continue;
    EqPos := Pos('=', Part);
    SetLength(Result, Count + 1);
    if EqPos > 0 then
    begin
      Result[Count].Key := UrlDecode(Copy(Part, 1, EqPos - 1), True);
      Result[Count].Value := UrlDecode(Copy(Part, EqPos + 1, Length(Part)), True);
    end
    else
    begin
      Result[Count].Key := UrlDecode(Part, True);
      Result[Count].Value := '';
    end;
    Inc(Count);
  end;
end;

function UrlBuildQuery(const Params: array of TUrlParam): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Params) do
  begin
    if I > 0 then
      Result := Result + '&';
    Result := Result + UrlEncode(Params[I].Key, True) + '=' +
              UrlEncode(Params[I].Value, True);
  end;
end;

function UrlGetQueryParam(const Query, Key: string; out Value: string): Boolean;
var
  Params: TUrlParamArray;
  I: Integer;
begin
  Params := UrlParseQuery(Query);
  for I := 0 to High(Params) do
    if Params[I].Key = Key then
    begin
      Value := Params[I].Value;
      exit(True);
    end;
  Value := '';
  Result := False;
end;

{$ENDIF}

end.
