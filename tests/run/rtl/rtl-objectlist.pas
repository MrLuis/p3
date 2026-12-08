{ Contnrs: TObjectList. Output identical to Free Pascal 3.2.2's
  (fpc -Mobjfpc -Sh).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff %S/rtl-objectlist.expected -
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff %S/rtl-objectlist.expected -
  RUN: %p3 --mode=objfpc -fseparate-units %s -o %t.sep
  RUN: %t.sep | diff %S/rtl-objectlist.expected -
}
program rtlobjectlist;
{$mode objfpc}{$H+}
uses sysutils, classes, contnrs;

type
  TItem = class
    Name: string;
    constructor Create(const AName: string);
    destructor Destroy; override;
  end;
  TSpecial = class(TItem)
  end;

constructor TItem.Create(const AName: string);
begin
  Name := AName;
end;

destructor TItem.Destroy;
begin
  writeln('  free ', Name);
  inherited Destroy;
end;

procedure Show(const what: string; l: TObjectList);
var
  i: longint;
begin
  write(what, ' (', l.Count, '):');
  for i := 0 to l.Count - 1 do
    if l[i] = nil then
      write(' nil')
    else
      write(' ', TItem(l[i]).Name);
  writeln;
end;

function ByName(a, b: pointer): longint;
begin
  Result := CompareStr(TItem(a).Name, TItem(b).Name);
end;

var
  l: TObjectList;
  a, b, c, d: TItem;
  base: TList;
begin
  l := TObjectList.Create;
  writeln('owns by default ', l.OwnsObjects);
  a := TItem.Create('a');
  b := TItem.Create('b');
  c := TSpecial.Create('c');
  writeln(l.Add(a), l.Add(c));
  l.Insert(1, b);
  Show('added', l);
  writeln('IndexOf ', l.IndexOf(c), ' ', l.IndexOf(nil));
  writeln('First ', TItem(l.First).Name, ' Last ', TItem(l.Last).Name);
  writeln('FindInstanceOf ', l.FindInstanceOf(TSpecial, true, 0), ' ',
          l.FindInstanceOf(TItem, false, 1), ' ', l.FindInstanceOf(TItem, true, 2),
          ' ', l.FindInstanceOf(TObject, true, 0));
  writeln('delete');
  l.Delete(0);
  Show('now', l);
  writeln('remove ', l.Remove(c));
  Show('now', l);
  writeln('extract');
  d := TItem(l.Extract(b));
  Show('now', l);
  writeln('still alive ', d.Name);
  l.Add(d);
  d := TItem.Create('d');
  l.Add(d);
  l.Add(nil);
  l.Add(TItem.Create('0'));
  writeln('replace');
  l[0] := TItem.Create('e');
  Show('now', l);
  l.Exchange(0, 1);
  l.Move(3, 0);
  l.Pack;
  Show('moved', l);
  l.Sort(@ByName);
  Show('sorted', l);
  writeln('shrink');
  l.Count := 2;
  Show('now', l);
  writeln('clear');
  l.Clear;
  Show('now', l);
  l.Add(TItem.Create('f'));
  writeln('through TList');
  base := l;
  base.Delete(0);
  l.Add(TItem.Create('g'));
  writeln('destroy');
  l.Free;

  l := TObjectList.Create(false);
  a := TItem.Create('mine');
  l.Add(a);
  l.Delete(0);
  l.Add(a);
  l.Free;
  writeln('not owned: ', a.Name);
  a.Free;
  try
    l := TObjectList.Create;
    l.Delete(0);
  except
    on e: EListError do
      writeln('EListError');
  end;
  l.Free;
end.
