{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Date and time utilities: Unix timestamps, calendar arithmetic, component
  extraction, comparisons, differences, and ISO-8601 / RFC 3339 formatting
  and parsing. Compatible with common Free Pascal / Delphi DateUtils names.

  Needs --mode=objfpc. }
unit dateutils;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses dateutils_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

const
  HoursPerDay = 24;
  MinsPerHour = 60;
  SecsPerMin = 60;
  MSecsPerSec = 1000;
  MinsPerDay = HoursPerDay * MinsPerHour;
  SecsPerHour = MinsPerHour * SecsPerMin;
  SecsPerDay = HoursPerDay * SecsPerHour;
  MSecsPerDay = SecsPerDay * MSecsPerSec;
  DaysPerWeek = 7;

  UnixDateDelta = 25569; { days from 1899-12-30 to 1970-01-01 }

  { Day of week constants matching ISO 8601 (Monday = 1 .. Sunday = 7) }
  DayMonday = 1;
  DayTuesday = 2;
  DayWednesday = 3;
  DayThursday = 4;
  DayFriday = 5;
  DaySaturday = 6;
  DaySunday = 7;

type
  EDateUtilsError = class(Exception);

function IsLeapYear(Year: Word): Boolean;
function DaysInAMonth(Year, Month: Word): Word;
function DaysInAYear(Year: Word): Word;

function EncodeDateTime(Year, Month, Day, Hour, Minute, Second, MilliSecond: Word): TDateTime;
procedure DecodeDateTime(Value: TDateTime; out Year, Month, Day, Hour, Minute, Second, MilliSecond: Word);

function YearOf(Value: TDateTime): Word;
function MonthOf(Value: TDateTime): Word;
function DayOf(Value: TDateTime): Word;
function HourOf(Value: TDateTime): Word;
function MinuteOf(Value: TDateTime): Word;
function SecondOf(Value: TDateTime): Word;
function MilliSecondOf(Value: TDateTime): Word;
function DayOfTheWeek(Value: TDateTime): Word; { 1=Mon .. 7=Sun }

function IncYear(Value: TDateTime; NumberOfYears: Integer = 1): TDateTime;
function IncMonth(Value: TDateTime; NumberOfMonths: Integer = 1): TDateTime;
function IncWeek(Value: TDateTime; NumberOfWeeks: Integer = 1): TDateTime;
function IncDay(Value: TDateTime; NumberOfDays: Integer = 1): TDateTime;
function IncHour(Value: TDateTime; NumberOfHours: Int64 = 1): TDateTime;
function IncMinute(Value: TDateTime; NumberOfMinutes: Int64 = 1): TDateTime;
function IncSecond(Value: TDateTime; NumberOfSeconds: Int64 = 1): TDateTime;
function IncMilliSecond(Value: TDateTime; NumberOfMilliSeconds: Int64 = 1): TDateTime;

function DaysBetween(const ANow, AThen: TDateTime): Int64;
function HoursBetween(const ANow, AThen: TDateTime): Int64;
function MinutesBetween(const ANow, AThen: TDateTime): Int64;
function SecondsBetween(const ANow, AThen: TDateTime): Int64;
function MilliSecondsBetween(const ANow, AThen: TDateTime): Int64;

function DateTimeToUnix(Value: TDateTime): Int64;
function UnixToDateTime(Value: Int64): TDateTime;

function DateToISO8601(Value: TDateTime): string;
function TryISO8601ToDate(const S: string; out Value: TDateTime): Boolean;
function ISO8601ToDate(const S: string): TDateTime;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function IsLeapYear(Year: Word): Boolean;
begin
  Result := ((Year mod 4) = 0) and (((Year mod 100) <> 0) or ((Year mod 400) = 0));
end;

function DaysInAMonth(Year, Month: Word): Word;
begin
  case Month of
    1, 3, 5, 7, 8, 10, 12: Result := 31;
    4, 6, 9, 11: Result := 30;
    2: if IsLeapYear(Year) then Result := 29 else Result := 28;
  else
    raise EDateUtilsError.Create('invalid month: ' + IntToStr(Month));
  end;
end;

function DaysInAYear(Year: Word): Word;
begin
  if IsLeapYear(Year) then
    Result := 366
  else
    Result := 365;
end;

function EncodeDateTime(Year, Month, Day, Hour, Minute, Second, MilliSecond: Word): TDateTime;
var
  D, T: TDateTime;
begin
  D := EncodeDate(Year, Month, Day);
  T := (Hour * 3600000.0 + Minute * 60000.0 + Second * 1000.0 + MilliSecond) / MSecsPerDay;
  if D >= 0 then
    Result := D + T
  else
    Result := D - T;
end;

procedure DecodeDateTime(Value: TDateTime; out Year, Month, Day, Hour, Minute, Second, MilliSecond: Word);
var
  FracDay: Double;
  TotalMS: Int64;
begin
  DecodeDate(Value, Year, Month, Day);
  FracDay := Abs(Value - Trunc(Value));
  TotalMS := Round(FracDay * MSecsPerDay);
  if TotalMS >= MSecsPerDay then
    TotalMS := MSecsPerDay - 1;
  Hour := Word(TotalMS div 3600000);
  TotalMS := TotalMS mod 3600000;
  Minute := Word(TotalMS div 60000);
  TotalMS := TotalMS mod 60000;
  Second := Word(TotalMS div 1000);
  MilliSecond := Word(TotalMS mod 1000);
end;

function YearOf(Value: TDateTime): Word;
var
  M, D: Word;
begin
  DecodeDate(Value, Result, M, D);
end;

function MonthOf(Value: TDateTime): Word;
var
  Y, D: Word;
begin
  DecodeDate(Value, Y, Result, D);
end;

function DayOf(Value: TDateTime): Word;
var
  Y, M: Word;
begin
  DecodeDate(Value, Y, M, Result);
end;

function HourOf(Value: TDateTime): Word;
var
  Y, M, D, N, S, MS: Word;
begin
  DecodeDateTime(Value, Y, M, D, Result, N, S, MS);
end;

function MinuteOf(Value: TDateTime): Word;
var
  Y, M, D, H, S, MS: Word;
begin
  DecodeDateTime(Value, Y, M, D, H, Result, S, MS);
end;

function SecondOf(Value: TDateTime): Word;
var
  Y, M, D, H, N, MS: Word;
begin
  DecodeDateTime(Value, Y, M, D, H, N, Result, MS);
end;

function MilliSecondOf(Value: TDateTime): Word;
var
  Y, M, D, H, N, S: Word;
begin
  DecodeDateTime(Value, Y, M, D, H, N, S, Result);
end;

function DayOfTheWeek(Value: TDateTime): Word;
var
  DayNum: Int64;
begin
  { 1899-12-30 was Saturday (6). }
  DayNum := Trunc(Value) + 5;
  Result := Word(((DayNum mod 7) + 7) mod 7) + 1;
end;

function IncMonth(Value: TDateTime; NumberOfMonths: Integer): TDateTime;
var
  Y, M, D, H, N, S, MS, MaxD: Word;
  TotalMonths, NewY, NewM: Integer;
begin
  DecodeDateTime(Value, Y, M, D, H, N, S, MS);
  TotalMonths := Integer(Y) * 12 + (Integer(M) - 1) + NumberOfMonths;
  if TotalMonths < 0 then
    raise EDateUtilsError.Create('date out of range');
  NewY := TotalMonths div 12;
  NewM := (TotalMonths mod 12) + 1;
  MaxD := DaysInAMonth(Word(NewY), Word(NewM));
  if D > MaxD then
    D := MaxD;
  Result := EncodeDateTime(Word(NewY), Word(NewM), D, H, N, S, MS);
end;

function IncYear(Value: TDateTime; NumberOfYears: Integer): TDateTime;
begin
  Result := IncMonth(Value, NumberOfYears * 12);
end;

function IncWeek(Value: TDateTime; NumberOfWeeks: Integer): TDateTime;
begin
  Result := Value + NumberOfWeeks * 7.0;
end;

function IncDay(Value: TDateTime; NumberOfDays: Integer): TDateTime;
begin
  Result := Value + NumberOfDays;
end;

function IncHour(Value: TDateTime; NumberOfHours: Int64): TDateTime;
begin
  Result := Value + (NumberOfHours / 24.0);
end;

function IncMinute(Value: TDateTime; NumberOfMinutes: Int64): TDateTime;
begin
  Result := Value + (NumberOfMinutes / 1440.0);
end;

function IncSecond(Value: TDateTime; NumberOfSeconds: Int64): TDateTime;
begin
  Result := Value + (NumberOfSeconds / 86400.0);
end;

function IncMilliSecond(Value: TDateTime; NumberOfMilliSeconds: Int64): TDateTime;
begin
  Result := Value + (NumberOfMilliSeconds / 86400000.0);
end;

function DaysBetween(const ANow, AThen: TDateTime): Int64;
begin
  Result := Trunc(Abs(ANow - AThen));
end;

function HoursBetween(const ANow, AThen: TDateTime): Int64;
begin
  Result := Trunc(Abs(ANow - AThen) * HoursPerDay);
end;

function MinutesBetween(const ANow, AThen: TDateTime): Int64;
begin
  Result := Trunc(Abs(ANow - AThen) * MinsPerDay);
end;

function SecondsBetween(const ANow, AThen: TDateTime): Int64;
begin
  Result := Trunc(Abs(ANow - AThen) * SecsPerDay);
end;

function MilliSecondsBetween(const ANow, AThen: TDateTime): Int64;
begin
  Result := Trunc(Abs(ANow - AThen) * MSecsPerDay);
end;

function DateTimeToUnix(Value: TDateTime): Int64;
begin
  Result := Round((Value - UnixDateDelta) * SecsPerDay);
end;

function UnixToDateTime(Value: Int64): TDateTime;
begin
  Result := (Value / SecsPerDay) + UnixDateDelta;
end;

function PadNum(V, Width: Integer): string;
begin
  Result := IntToStr(V);
  while Length(Result) < Width do
    Result := '0' + Result;
end;

function DateToISO8601(Value: TDateTime): string;
var
  Y, M, D, H, N, S, MS: Word;
begin
  DecodeDateTime(Value, Y, M, D, H, N, S, MS);
  Result := PadNum(Y, 4) + '-' + PadNum(M, 2) + '-' + PadNum(D, 2) + 'T' +
            PadNum(H, 2) + ':' + PadNum(N, 2) + ':' + PadNum(S, 2) + 'Z';
end;

function ParseDigits(const S: string; StartPos, Count: Integer; out Val: Integer): Boolean;
var
  I: Integer;
begin
  Val := 0;
  if StartPos + Count - 1 > Length(S) then
    exit(False);
  for I := StartPos to StartPos + Count - 1 do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      exit(False);
    Val := Val * 10 + (Ord(S[I]) - Ord('0'));
  end;
  Result := True;
end;

function TryISO8601ToDate(const S: string; out Value: TDateTime): Boolean;
var
  Y, M, D, H, N, Sec, MS, TzH, TzM, TzOff, P: Integer;
  TzSign: Integer;
begin
  Value := 0;
  if Length(S) < 10 then
    exit(False);
  if (S[5] <> '-') or (S[8] <> '-') then
    exit(False);
  if (not ParseDigits(S, 1, 4, Y)) or
     (not ParseDigits(S, 6, 2, M)) or
     (not ParseDigits(S, 9, 2, D)) then
    exit(False);
  if (M < 1) or (M > 12) or (D < 1) or (D > DaysInAMonth(Word(Y), Word(M))) then
    exit(False);

  H := 0; N := 0; Sec := 0; MS := 0;
  if Length(S) = 10 then
  begin
    Value := EncodeDateTime(Word(Y), Word(M), Word(D), 0, 0, 0, 0);
    exit(True);
  end;

  if (S[11] <> 'T') and (S[11] <> 't') and (S[11] <> ' ') then
    exit(False);
  if Length(S) < 19 then
    exit(False);
  if (S[14] <> ':') or (S[17] <> ':') then
    exit(False);
  if (not ParseDigits(S, 12, 2, H)) or
     (not ParseDigits(S, 15, 2, N)) or
     (not ParseDigits(S, 18, 2, Sec)) then
    exit(False);
  if (H > 23) or (N > 59) or (Sec > 59) then
    exit(False);

  P := 20;
  if (P <= Length(S)) and (S[P] = '.') then
  begin
    Inc(P);
    if (P + 2 <= Length(S)) and ParseDigits(S, P, 3, MS) then
      Inc(P, 3)
    else
      exit(False);
    while (P <= Length(S)) and (S[P] >= '0') and (S[P] <= '9') do
      Inc(P);
  end;

  TzOff := 0;
  if P <= Length(S) then
  begin
    if (S[P] = 'Z') or (S[P] = 'z') then
      Inc(P)
    else if (S[P] = '+') or (S[P] = '-') then
    begin
      if S[P] = '+' then TzSign := 1 else TzSign := -1;
      Inc(P);
      if (not ParseDigits(S, P, 2, TzH)) then
        exit(False);
      Inc(P, 2);
      if (P <= Length(S)) and (S[P] = ':') then
        Inc(P);
      if (not ParseDigits(S, P, 2, TzM)) then
        exit(False);
      Inc(P, 2);
      TzOff := TzSign * (TzH * 60 + TzM);
    end
    else
      exit(False);
  end;
  if P <= Length(S) then
    exit(False);

  Value := EncodeDateTime(Word(Y), Word(M), Word(D), Word(H), Word(N), Word(Sec), Word(MS));
  if TzOff <> 0 then
    Value := IncMinute(Value, -TzOff);
  Result := True;
end;

function ISO8601ToDate(const S: string): TDateTime;
begin
  if not TryISO8601ToDate(S, Result) then
    raise EDateUtilsError.Create('invalid ISO-8601 date/time: ' + S);
end;

{$ENDIF}

end.
