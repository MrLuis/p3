program features;
{ Declarations and uses of most of the language, for the index's coverage. }

const
  Limit = 10;
  Greeting = 'hi';

type
  TColor = (Red, Green, Blue);
  TColors = set of TColor;
  TRange = 1..Limit;
  TVec = array[TRange] of integer;
  PNode = ^TNode;
  TNode = record
    Value: integer;
    Next: PNode;
  end;
  TVariant = record
    case Tag: boolean of
      true: (AsInt: integer);
      false: (AsReal: double);
  end;
  TProc = procedure(n: integer);

  TAnimal = class
  private
    FName: string;
    procedure SetName(const AValue: string);
  protected
    Legs: integer;
  public
    constructor Create(const AName: string);
    destructor Destroy; override;
    function Speak: string; virtual;
    class function Kingdom: string;
    property Name: string read FName write SetName;
  end;

  TDog = class(TAnimal)
  public
    function Speak: string; override;
  end;

var
  Counter: integer;
  Colors: TColors;
  List: TVec;
  Head: PNode;
  Pet: TAnimal;
  Callback: TProc;

procedure TAnimal.SetName(const AValue: string);
begin
  FName := AValue;
end;

constructor TAnimal.Create(const AName: string);
begin
  inherited Create;
  FName := AName;
  Legs := 4;
end;

destructor TAnimal.Destroy;
begin
  inherited Destroy;
end;

function TAnimal.Speak: string;
begin
  Result := '...';
end;

class function TAnimal.Kingdom: string;
begin
  Result := 'animalia';
end;

function TDog.Speak: string;
begin
  Result := 'woof from ' + Name;
end;

function Fib(n: integer): integer;
  function Helper(k: integer): integer;
  begin
    if k < 2 then Helper := k else Helper := Fib(k - 1) + Fib(k - 2);
  end;
begin
  Fib := Helper(n);
end;

procedure Show(n: integer);
begin
  writeln(n);
end;

procedure Fill(var v: TVec; const first: integer);
var
  i: integer;
begin
  for i := 1 to Limit do
    v[i] := first + i;
end;

var
  Rec: TVariant;
  Found: boolean;
  K: integer;

begin
  Counter := Limit;
  Colors := [Red, Blue];
  Fill(List, 1);
  New(Head);
  Head^.Value := List[2];
  Head^.Next := nil;
  Dispose(Head);
  Pet := TDog.Create('rex');
  try
    writeln(Pet.Speak, ' ', Pet.Name, ' ', TAnimal.Kingdom, Greeting);
    Pet.Name := 'max';
  finally
    Pet.Free;
  end;
  try
    K := 1 div (Counter - Counter);
  except
    on E: Exception do
      writeln(E.Message);
  end;
  Callback := @Show;
  Callback(Fib(10));
  Rec.Tag := true;
  Rec.AsInt := 3;
  with Rec do
    Found := Tag;
  case Counter of
    1, 2: writeln('low');
    Limit: writeln('limit');
  else
    writeln('other');
  end;
  while Counter > 0 do
    Dec(Counter);
  repeat
    Inc(K);
  until K > 3;
  if Green in Colors then writeln('green');
  writeln(`k=${K} limit=${Limit}`);
  writeln(Found);
end.
