{ Uses what p3proto wrote for every.proto (p3proto.test). }
{$H+}
program use;
uses sysutils, protobuf, every_pb, sub_shared_types_pb, sub_deep_pb,
  google_protobuf_struct_pb, google_protobuf_timestamp_pb, google_protobuf_duration_pb,
  google_protobuf_any_pb, google_protobuf_empty_pb, google_protobuf_wrappers_pb,
  google_protobuf_field_mask_pb, google_rpc_status_pb;

function Hex(const S: string): string;
const
  Digits = '0123456789abcdef';
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    Result := Result + Digits[Ord(S[i]) shr 4 + 1] + Digits[Ord(S[i]) and 15 + 1];
end;

{ M written, read into Other, and written again }
procedure Both(const What: string; M, Other: TProtoMessage; Show: Boolean = true);
var
  s: string;
begin
  s := M.ToBytes;
  Other.FromBytes(s);
  if Show then
    Writeln(What, ' ', M.ProtoName, ' ', Length(s), ': ', Hex(s))
  else
    Writeln(What, ' ', M.ProtoName, ' ', Length(s));
  if (Other.ToBytes <> s) or (Other.UnknownFields <> '') then
    Writeln('  NOT THE SAME: ', Hex(Other.ToBytes));
  Other.Clear;
  if Other.ToBytes <> '' then
    Writeln('  NOT CLEAR: ', Hex(Other.ToBytes));
end;

procedure FillScalars(S: TScalars);
begin
  S.ADouble := -1.5;
  S.AFloat := 0.25;
  S.AnInt32 := -7;
  S.AnInt64 := Low(Int64);
  S.AUint32 := High(Cardinal);
  S.AUint64 := High(QWord);
  S.ASint32 := -8;
  S.ASint64 := -9;
  S.AFixed32 := 10;
  S.AFixed64 := 11;
  S.ASfixed32 := -12;
  S.ASfixed64 := -13;
  S.ABool := true;
  S.AString := 'text';
  S.ABytes := #0#255;
  S.AColor := COLOR_NEGATIVE;
  S.Last := 1;
end;

procedure Scalars;
var
  a, b: TScalars owned;
begin
  a := TScalars.Create;
  b := TScalars.Create;
  Both('empty', a, b);
  FillScalars(a);
  Both('full', a, b);
  a.Clear;
  { -0.0 is not the default; a number that the enumeration does not have }
  a.ADouble := -0.0;
  a.AFloat := -0.0;
  a.AColor := 77;
  Both('minus zero', a, b);
end;

procedure Repeateds;
var
  a, b: TRepeated owned;
begin
  a := TRepeated.Create;
  b := TRepeated.Create;
  a.Doubles := [1, 2];
  a.Floats := [3, 4];
  a.Int32s := [5, -6];
  a.Int64s := [7, -8];
  a.Uint32s := [9, 300];
  a.Uint64s := [11, 12];
  a.Sint32s := [-13, 14];
  a.Sint64s := [-15, 16];
  a.Fixed32s := [17, 18];
  a.Fixed64s := [19, 20];
  a.Sfixed32s := [-21, 22];
  a.Sfixed64s := [-23, 24];
  a.Bools := [true, false];
  a.Strings := ['', 'x'];
  a.Bytes := [#1, ''];
  a.Colors := [COLOR_RED, 99];
  a.LooseColors := [COLOR_HEX, COLOR_NONE];
  SetLength(a.Messages, 2);
  a.Messages[0] := TScalars.Create;
  a.Messages[1] := TScalars.Create;
  a.Messages[1].AnInt32 := 1;
  Both('repeated', a, b);
end;

procedure Optionals;
var
  a, b: TOptionals owned;
begin
  a := TOptionals.Create;
  b := TOptionals.Create;
  Writeln(a.HasNumber, ' ', a.HasText, ' ', a.Message = nil);
  { set to the default, they are there }
  a.Number := 0;
  a.Text := '';
  a.Flag := false;
  a.Real := 0;
  a.Color := COLOR_NONE;
  a.Raw := '';
  a.Message := TScalars.Create;
  b.FromBytes(a.ToBytes);
  Writeln(b.HasNumber, ' ', b.HasText, ' ', b.HasFlag, ' ', b.HasReal, ' ', b.HasColor, ' ',
          b.HasRaw, ' ', b.Message <> nil);
  Both('there', a, b);
  a.ClearText;
  a.ClearNumber;
  a.Message := nil;
  Both('some', a, b);
end;

procedure Choices;
var
  a, b: TChoice owned;
begin
  a := TChoice.Create;
  b := TChoice.Create;
  Writeln(a.WhatCase = Choice_What_None);
  a.Name := '';
  Writeln(a.WhatCase = Choice_What_Name);
  Both('name', a, b);
  a.Scalars := TScalars.Create;
  a.Scalars.AnInt32 := 5;
  a.Yes := false;
  Writeln(a.WhatCase, ' ', a.OtherThingCase);
  Both('message', a, b);
  a.Again := TChoice.Create;
  a.Again.Number := -1;
  Writeln(a.WhatCase, ' ', a.Scalars = nil);
  a.Again := a.Again;
  a.Between := 4;
  Both('again', a, b);
  a.Scalars := nil;             { (it was not there: nothing changes) }
  Writeln(a.WhatCase);
  a.Again := nil;
  Writeln(a.WhatCase);
  { two of a oneof in the bytes: the last one is it; the same message twice is
    merged }
  a.FromBytes(#$22#1'n'#$1a#2#$18#3#$1a#2#$20#4#$10#5);
  Writeln(a.WhatCase, ' ', a.Number, ' "', a.Name, '" ', a.Scalars = nil);
  a.FromBytes(#$22#1'n'#$1a#2#$18#3#$1a#2#$20#4);
  Writeln(a.WhatCase, ' ', a.Scalars.AnInt32, ' ', a.Scalars.AnInt64);
end;

procedure Mapped;
var
  a, b: TMaps owned;
  i: Integer;
begin
  a := TMaps.Create;
  b := TMaps.Create;
  SetLength(a.Counts, 3);
  for i := 0 to 2 do
    a.Counts[i] := TMaps_CountsEntry.Create;
  a.Counts[0].Key := 'one';
  a.Counts[0].Value := 1;
  a.Counts[2].Key := 'one';
  a.Counts[2].Value := 111;
  SetLength(a.ById, 1);
  a.ById[0] := TMaps_ByIdEntry.Create;
  a.ById[0].Key := -4;
  a.ById[0].Value := TScalars.Create;
  SetLength(a.YesNo, 1);
  a.YesNo[0] := TMaps_YesNoEntry.Create;
  a.YesNo[0].Key := true;
  a.YesNo[0].Value := 'yes';
  SetLength(a.FarAway, 1);
  a.FarAway[0] := TMaps_FarAwayEntry.Create;
  a.FarAway[0].Value := TShared_Inner.Create;
  a.FarAway[0].Value.S := 'far';
  Both('maps', a, b);
  Writeln(a.FindCounts('one'), ' ', a.FindCounts(''), ' ', a.FindCounts('two'), ' ',
          a.FindById(-4), ' ', a.FindYesNo(false), ' ', a.FindColors(1));
end;

procedure Nested;
var
  a, b: TOuter owned;
begin
  a := TOuter.Create;
  b := TOuter.Create;
  a.Middle := TOuter_Middle.Create;
  a.Middle.Kind := Outer_Middle_KNOWN;
  a.Middle.Inner := TOuter_Middle_Inner.Create;
  a.Middle.Inner.X := 1;
  a.Middle.Inner.Up := TOuter.Create;
  a.Middle.Inner.Up.Kind := Outer_Middle_KNOWN;
  SetLength(a.Middle.Inners, 2);
  a.Middle.Inners[0] := TOuter_Middle_Inner.Create;
  a.Middle.Inners[1] := TOuter_Middle_Inner.Create;
  a.Inner := TOuter_Middle_Inner.Create;
  a.Empty := every_pb.TEmpty.Create;
  Both('nested', a, b);
end;

procedure Named;
var
  a, b: TNames owned;
  c, d: Tnames_ owned;
begin
  a := TNames.Create;
  b := TNames.Create;
  a.Type_ := 1;
  a.End_ := 2;
  a.Clear_ := 3;
  a.Length_ := 4;
  a.Integer_ := 5;
  a.FooBar := 6;
  a.FooBar_ := 7;
  a.Foobar__ := 8;
  a._3d := 9;
  a.Age := 10;
  a.HasAge_ := true;
  a.ClearAge_ := true;
  a.String_ := 'thirteen';
  a.Error := 'fifteen';
  a.ResultCase_ := 16;
  a.FindAMap_ := 18;
  a.R := 19;
  a.Message := 20;
  a.FHasAge_ := 21;
  a.AValue_ := 22;
  a.Self_ := [23];
  a.Create_ := 24;
  Both('names', a, b);
  Writeln(a.HasAge, ' ', a.ResultCase = Names_Result_Error, ' ', begin_);
  c := Tnames_.Create;
  d := Tnames_.Create;
  c.Names := TNames.Create;
  Both('names', c, d);
end;

procedure Imports;
var
  a, b: TImported owned;
begin
  a := TImported.Create;
  b := TImported.Create;
  a.When := TTimestamp.Create;
  a.When.Seconds := 1700000000;
  a.When.Nanos := 5;
  a.HowLong := TDuration.Create;
  a.HowLong.Seconds := -3;
  a.Any := TAny.Create;
  a.Any.TypeUrl := 'type.googleapis.com/' + a.When.ProtoName;
  a.Any.Value := a.When.ToBytes;
  a.Data := TStruct.Create;
  SetLength(a.Data.Fields, 1);
  a.Data.Fields[0] := TStruct_FieldsEntry.Create;
  a.Data.Fields[0].Key := 'list';
  a.Data.Fields[0].Value := TValue.Create;
  a.Data.Fields[0].Value.ListValue := TListValue.Create;
  SetLength(a.Data.Fields[0].Value.ListValue.Values, 2);
  a.Data.Fields[0].Value.ListValue.Values[0] := TValue.Create;
  a.Data.Fields[0].Value.ListValue.Values[0].NumberValue := 0;
  a.Data.Fields[0].Value.ListValue.Values[1] := TValue.Create;
  a.Data.Fields[0].Value.ListValue.Values[1].NullValue := NULL_VALUE;
  a.Maybe := TInt32Value.Create;
  a.Shared := TShared.Create;
  a.Shared.Inner := TShared_Inner.Create;
  a.Deep := TDeep.Create;
  a.Deep.Deeper := TDeep.Create;
  a.Deep.Deeper.Level := 2;
  a.Status := TStatus.Create;
  a.Status.Code := 5;
  a.Status.Message := 'not found';
  a.Nothing := google_protobuf_empty_pb.TEmpty.Create;
  a.Sizes := [LARGE, SMALL];
  Both('imported', a, b);
end;

{ what an older program does not know, it keeps }
procedure Older;
var
  a: TScalars owned;
  b: every_pb.TEmpty owned;
  s: string;
begin
  a := TScalars.Create;
  FillScalars(a);
  s := a.ToBytes;
  b := every_pb.TEmpty.Create;
  b.FromBytes(s);
  Writeln('kept: ', b.ToBytes = s, ' ', Length(b.UnknownFields));
  { a field with another type than ours is one that we do not know }
  a.FromBytes(#$1a#1'x'#$20#3);
  Writeln(a.AnInt32, ' ', a.AnInt64, ' ', Hex(a.UnknownFields), ' ', Hex(a.ToBytes));
end;

begin
  Scalars;
  Repeateds;
  Optionals;
  Choices;
  Mapped;
  Nested;
  Named;
  Imports;
  Older;
end.
