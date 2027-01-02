{ Unit generics.collections: TList, TQueue, TStack, TDictionary, THashSet.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/generics-collections.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/generics-collections.expected
}
program generics_collections_test;

{$H+}

uses SysUtils, generics.collections;

procedure TestList;
var
  L: specialize TList<Integer>;
  X, Sum: Integer;
  Arr: specialize TGCArray<Integer>;
  Caught: Boolean;
begin
  L := specialize TList<Integer>.Create;
  try
    L.Add(10);
    L.Add(20);
    L.Add(30);
    L.Insert(1, 15);
    L.AddRange([40, 50]);
    WriteLn('list count=', L.Count, ' first=', L.First, ' last=', L.Last);
    WriteLn('list[1]=', L[1], ' idx20=', L.IndexOf(20), ' has99=', L.Contains(99));
    L[0] := 11;
    X := L.Extract(2);
    WriteLn('list extract=', X, ' remove30=', L.Remove(30), ' count=', L.Count);
    Sum := 0;
    for X in L do
      Sum := Sum + X;
    Arr := L.ToArray;
    WriteLn('list sum=', Sum, ' arrlen=', Length(Arr));
    L.TrimExcess;
    WriteLn('list trimmed=', L.Capacity = L.Count);
    L.Clear;
    WriteLn('list cleared=', L.Count);
    Caught := False;
    try
      WriteLn(L.First);
    except
      on E: ECollectionError do
        Caught := True;
    end;
    WriteLn('list emptyexc=', Caught);
  finally
    L.Free;
  end;
end;

procedure TestQueue;
var
  Q: specialize TQueue<Integer>;
  I, X, Sum: Integer;
  Arr: specialize TGCArray<Integer>;
begin
  Q := specialize TQueue<Integer>.Create(2);
  try
    for I := 1 to 20 do
      Q.Enqueue(I);
    WriteLn('queue count=', Q.Count, ' peek=', Q.Peek);
    Sum := 0;
    for X in Q do
      Sum := Sum + X;
    WriteLn('queue sum=', Sum);
    WriteLn('queue deq=', Q.Dequeue, ' ', Q.Dequeue, ' ', Q.Dequeue);
    Arr := Q.ToArray;
    WriteLn('queue arr0=', Arr[0], ' count=', Q.Count);
    Q.Clear;
    WriteLn('queue trydeq=', Q.TryDequeue(X), ' trypeek=', Q.TryPeek(X));
  finally
    Q.Free;
  end;
end;

procedure TestStack;
var
  S: specialize TStack<string>;
  X: string;
  Arr: specialize TGCArray<string>;
begin
  S := specialize TStack<string>.Create;
  try
    S.Push('a');
    S.Push('b');
    S.Push('c');
    WriteLn('stack count=', S.Count, ' peek=', S.Peek);
    Arr := S.ToArray;
    WriteLn('stack top=', Arr[0], ' ', Arr[1], ' ', Arr[2]);
    WriteLn('stack pop=', S.Pop);
    S.Push('d');
    for X in S do
      Write(X, ' ');
    WriteLn;
    S.Clear;
    WriteLn('stack trypop=', S.TryPop(X), ' trypeek=', S.TryPeek(X));
  finally
    S.Free;
  end;
end;

procedure TestDictionary;
var
  D: specialize TDictionary<string, Integer>;
  V, I, Sum: Integer;
  P: specialize TPair<string, Integer>;
  Keys: specialize TGCArray<string>;
  Caught: Boolean;
begin
  D := specialize TDictionary<string, Integer>.Create;
  try
    D.Add('one', 1);
    D.Add('two', 2);
    D.AddOrSetValue('two', 22);
    D['three'] := 3;
    WriteLn('dict count=', D.Count, ' two=', D['two'], ' has1=', D.ContainsKey('one'));
    Caught := False;
    try
      D.Add('one', 99);
    except
      on E: ECollectionError do
        Caught := True;
    end;
    WriteLn('dict dupexc=', Caught);
    Caught := False;
    try
      V := D['missing'];
    except
      on E: EKeyNotFound do
        Caught := True;
    end;
    WriteLn('dict missingexc=', Caught, ' try=', D.TryGetValue('missing', V));
    WriteLn('dict rem=', D.Remove('two'), ' rem2=', D.Remove('two'), ' count=', D.Count);
    Sum := 0;
    for P in D do
      Sum := Sum + P.Value;
    Keys := D.Keys;
    WriteLn('dict sum=', Sum, ' keyslen=', Length(Keys));

    { Growth, tombstones and rehash stress }
    for I := 1 to 200 do
      D.AddOrSetValue('k' + IntToStr(I), I);
    for I := 1 to 150 do
      D.Remove('k' + IntToStr(I));
    WriteLn('dict stress=', D.Count, ' k175=', D['k175'], ' k10=', D.ContainsKey('k10'));
    D.Clear;
    WriteLn('dict cleared=', D.Count);
  finally
    D.Free;
  end;
end;

procedure TestHashSet;
var
  S: specialize THashSet<Integer>;
  I, Sum: Integer;
begin
  S := specialize THashSet<Integer>.Create;
  try
    WriteLn('set add1=', S.Add(10), ' dup=', S.Add(10), ' add2=', S.Add(20));
    WriteLn('set has10=', S.Contains(10), ' has30=', S.Contains(30), ' count=', S.Count);
    WriteLn('set rem10=', S.Remove(10), ' has10=', S.Contains(10), ' count=', S.Count);
    for I := 1 to 100 do
      S.Add(I);
    for I := 1 to 50 do
      S.Remove(I);
    Sum := 0;
    for I in S do
      Sum := Sum + I;
    WriteLn('set count=', S.Count, ' sum=', Sum);
    S.Clear;
    WriteLn('set cleared=', S.Count);
  finally
    S.Free;
  end;
end;

begin
  TestList;
  TestQueue;
  TestStack;
  TestDictionary;
  TestHashSet;
end.
