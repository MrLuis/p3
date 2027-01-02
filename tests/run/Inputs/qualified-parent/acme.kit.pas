unit Acme.Kit;
{$modeswitch advancedrecords}{$modeswitch typehelpers}
{$interfaces corba}

interface

const
  First = 2;
  Last = 5;

type
  IRunner = interface
    function Run: longint;
  end;

  { a class whose passes are classes nested in it }
  TGraph = class
  public
    type
      TPass = class
      protected
        FName: string;
      public
        constructor Create(const AName: string);
        destructor Destroy; override;
        function Name: string; virtual;
        class function Kind: string; virtual;
        type
          TStep = class
            function Cost: longint; virtual;
          end;
      end;
      { siblings of it, with the plain and the qualified name }
      TComputePass = class(TPass)
        function Name: string; override;
      end;
      TRenderPass = class(TGraph.TComputePass)
        class function Kind: string; override;
      end;
      TDeepStep = class(TGraph.TPass.TStep)
      end;
      IRun = IRunner;
  private
    type
      THidden = class
      end;
      { a private one of its own class }
      TSeen = class(TGraph.THidden)
      end;
  end;

  TRec = record
    type
      TNode = class
        Value: longint;
      end;
    var
      X: longint;
  end;

  TBase = class
    class function Level: longint; virtual;
  end;

  THelp = type helper for longint
    function Twice: longint;
  end;

var
  Freed: longint;

implementation

constructor TGraph.TPass.Create(const AName: string);
begin
  FName := AName;
end;

destructor TGraph.TPass.Destroy;
begin
  Freed := Freed + 1;
  inherited Destroy;
end;

function TGraph.TPass.Name: string;
begin
  Name := 'pass ' + FName;
end;

class function TGraph.TPass.Kind: string;
begin
  Kind := 'pass';
end;

function TGraph.TPass.TStep.Cost: longint;
begin
  Cost := 1;
end;

function TGraph.TComputePass.Name: string;
begin
  Name := 'compute ' + inherited Name;
end;

class function TGraph.TRenderPass.Kind: string;
begin
  Kind := 'render ' + inherited Kind;
end;

class function TBase.Level: longint;
begin
  Level := 1;
end;

function THelp.Twice: longint;
begin
  Twice := 2 * Self;
end;

end.
