{ The board on the shop's wall: every order and how far it is. Many tasks
  write on it, and many look at it. }
unit board;

{$H+}

interface

uses threading, cafe_pb;

type
  TBoardLine = record
    Number, Stage: Integer;
    Customer, Drink, Problem: string;
    Changed: Int64;                  { the board's change that wrote it last }
  end;
  TBoardLines = array of TBoardLine;

  TBoard = class
  private
    FLock, FChange: Pointer;
    FLines: TBoardLines;             { order N is FLines[N - 1] }
    FChanges: Int64;
    procedure Mark(I: Integer);
    function Since(Seen: Int64; Number: Integer): TBoardLines;
  public
    constructor Create;
    destructor Destroy; override;
    { a new order; its number }
    function Add(const Customer, Drink: string): Integer;
    procedure Update(Number, Stage: Integer; const Problem: string = '');
    function Has(Number: Integer): Boolean;
    { waits for lines (all, or the one of Number) that changed after Seen,
      which then says how far they go. One that changed twice comes once, as it
      is now: who is slow misses steps, and nothing piles up for them }
    function Next(var Seen: Int64; Number: Integer): TBoardLines;
  end;

implementation

constructor TBoard.Create;
begin
  inherited Create;
  FLock := pas_mutex_new;
  FChange := pas_waitq_new;
end;

destructor TBoard.Destroy;
begin
  pas_waitq_free(FChange);
  pas_mutex_free(FLock);
  inherited Destroy;
end;

{ (the lock is held in the next two) }
procedure TBoard.Mark(I: Integer);
begin
  FChanges := FChanges + 1;
  FLines[I].Changed := FChanges;
  pas_waitq_broadcast(FChange);
end;

function TBoard.Since(Seen: Int64; Number: Integer): TBoardLines;
var
  i, n: Integer;
begin
  Result := nil;
  n := 0;
  for i := 0 to High(FLines) do
    if (FLines[i].Changed > Seen) and ((Number = 0) or (Number = FLines[i].Number)) then
    begin
      SetLength(Result, n + 1);
      Result[n] := FLines[i];
      n := n + 1;
    end;
end;

function TBoard.Add(const Customer, Drink: string): Integer;
var
  i: Integer;
begin
  pas_mutex_lock(FLock);
  i := Length(FLines);
  SetLength(FLines, i + 1);
  FLines[i].Number := i + 1;
  FLines[i].Customer := Customer;
  FLines[i].Drink := Drink;
  FLines[i].Stage := STAGE_UNKNOWN;
  Mark(i);
  pas_mutex_unlock(FLock);
  Result := i + 1;
end;

procedure TBoard.Update(Number, Stage: Integer; const Problem: string);
begin
  pas_mutex_lock(FLock);
  FLines[Number - 1].Stage := Stage;
  FLines[Number - 1].Problem := Problem;
  Mark(Number - 1);
  pas_mutex_unlock(FLock);
end;

function TBoard.Has(Number: Integer): Boolean;
begin
  pas_mutex_lock(FLock);
  Result := (Number >= 1) and (Number <= Length(FLines));
  pas_mutex_unlock(FLock);
end;

function TBoard.Next(var Seen: Int64; Number: Integer): TBoardLines;
begin
  pas_mutex_lock(FLock);
  try
    Result := Since(Seen, Number);
    while Length(Result) = 0 do
    begin
      { gives the lock up meanwhile, and parks the task }
      pas_waitq_wait(FChange, FLock);
      Result := Since(Seen, Number);
    end;
    Seen := FChanges;
  finally
    pas_mutex_unlock(FLock);
  end;
end;

end.
