program main;
{$modeswitch advancedrecords}{$modeswitch typehelpers}
{$interfaces corba}

uses Acme, Acme.Kit;

type
  { a nested class of another class, of a unit }
  TBlur = class(TGraph.TRenderPass)
  private
    FRuns: longint;
  public
    constructor Create;
    function Name: string; override;
    class function Kind: string; override;
  end;

  { the unit's name too, a class nested twice, one nested in a record }
  TFog = class(Acme.Kit.TGraph.TPass);
  TStep = class(TGraph.TPass.TStep)
    function Cost: longint; override;
  end;
  TStep2 = class(Acme.Kit.TGraph.TDeepStep)
  end;
  TNode = class(TRec.TNode)
    Next: TRec.TNode;
  end;
  TPlain = class(Acme.Kit.TBase)
    class function Level: longint; override;
  end;
  TOther = class(Acme.Kit.TGraph)
  end;

  { the interfaces after it, and alone }
  TBoth = class(TGraph.TPass, TGraph.IRun)
    function Run: longint;
  end;
  TAlone = class(Acme.Kit.IRunner)
    function Run: longint;
  end;
  IMore = interface(TGraph.IRun)
    function More: longint;
  end;
  IMost = interface(Acme.Kit.IRunner)
  end;
  TMore = class(TGraph.TPass, IMore, Acme.Kit.IRunner)
    function Run: longint;
    function More: longint;
  end;

  { an inherited nested class, in a class declared forward before, and while
    the class is being declared }
  TScene = class;
  TSceneRef = class of Acme.Kit.TBase;
  TScene = class(TGraph)
  public
    type
      TSky = class(TScene.TComputePass)
      end;
      TSun = class(TScene.TSky)
      end;
    var
      Sky: TScene.TSky;
  end;
  TMoon = class(TScene.TSun)
  end;

  { in and around a generic }
  generic TBox<T> = class(TGraph.TPass.TStep)
  public
    type
      TItem = class
        V: T;
      end;
      TBigItem = class(TBox.TItem)
        W: T;
      end;
    var
      Item: TBigItem;
  end;
  TIntBox = specialize TBox<longint>;
  TIntItem = class(TIntBox.TBigItem)
  end;

  { the other places for such a name }
  TMoreHelp = type helper(Acme.Kit.THelp) for longint
    function Thrice: longint;
  end;
  PRec = ^Acme.Kit.TRec;
  TRange = Acme.Kit.First..Acme.Kit.Last;

constructor TBlur.Create;
begin
  inherited Create('blur');
  FRuns := Length(FName);
end;

function TBlur.Name: string;
begin
  Name := 'my ' + inherited Name;
end;

class function TBlur.Kind: string;
begin
  Kind := 'blur ' + inherited Kind;
end;

function TStep.Cost: longint;
begin
  Cost := 10 + inherited Cost;
end;

class function TPlain.Level: longint;
begin
  Level := 1 + inherited Level;
end;

function TBoth.Run: longint;
begin
  Run := Length(Name);
end;

function TAlone.Run: longint;
begin
  Run := 7;
end;

function TMore.Run: longint;
begin
  Run := 8;
end;

function TMore.More: longint;
begin
  More := 9;
end;

function TMoreHelp.Thrice: longint;
begin
  Thrice := 3 * Self;
end;

var
  pass: TGraph.TPass;
  step: TGraph.TPass.TStep;
  node: TRec.TNode;
  i1: IRunner;
  i2: IMore;
  both: TBoth;
  alone: TAlone;
  more: TMore;
  item: TIntItem;
  ref: TSceneRef;
  rec: TRec;
  p: PRec;
  r: TRange;
  a: array[Acme.Kit.First..Acme.Kit.Last] of byte;
  n: longint;
begin
  pass := TBlur.Create;
  writeln(pass.Name, ', ', pass.Kind, ', ', (pass as TBlur).FRuns);
  writeln(pass is TGraph.TRenderPass, ' ', pass is TBlur, ' ', pass is TFog);
  writeln(pass.ClassName, ' of ', pass.ClassParent.ClassName, ' of ',
          pass.ClassParent.ClassParent.ClassName);
  pass.Free;
  pass := TFog.Create('fog');
  writeln(pass.Name, ', ', pass.Kind, ', ', pass is TGraph.TRenderPass);
  pass.Free;
  step := TStep.Create;
  writeln(step.Cost, ' ', step.ClassParent.ClassName);
  step.Free;
  step := TStep2.Create;
  writeln(step.Cost, ' ', step.ClassParent.ClassName);
  step.Free;
  node := TNode.Create;
  node.Value := 3;
  writeln(node.Value, ' ', node.ClassParent.ClassName);
  node.Free;
  ref := TPlain;
  writeln(ref.Level, ' ', TPlain.ClassParent.ClassName, ' ', TOther.ClassParent.ClassName);

  both := TBoth.Create('both');
  i1 := both;
  writeln(i1.Run);
  both.Free;
  alone := TAlone.Create;
  i1 := alone;
  writeln(i1.Run);
  alone.Free;
  more := TMore.Create('more');
  i2 := more;
  i1 := more;
  writeln(i1.Run, ' ', i2.Run, ' ', i2.More);
  more.Free;

  pass := TMoon.Create('moon');
  writeln(pass.Name, ' ', pass is TScene.TSky, ' ', pass.ClassParent.ClassName, ' ',
          pass.ClassParent.ClassParent.ClassName);
  pass.Free;

  item := TIntItem.Create;
  item.V := 4;
  item.W := 5;
  writeln(item.V + item.W, ' ', item is TIntBox.TItem, ' ', TIntBox.ClassParent.ClassName);
  item.Free;

  n := 7;
  writeln(n.Twice, ' ', n.Thrice);
  rec.X := 6;
  p := @rec;
  r := Low(TRange);
  writeln(p^.X, ' ', r, ' ', High(TRange), ' ', Low(a), ' ', High(a));
  writeln('freed ', Acme.Kit.Freed);
end.
