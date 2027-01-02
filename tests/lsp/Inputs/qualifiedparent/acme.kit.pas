unit Acme.Kit;

interface

type
  TGraph = class
    type
      TPass = class
        function Name: string; virtual;
        type
          TStep = class
          end;
      end;
      TRender = class(TGraph.TPass)
      end;
  end;

  TShape = class
    type
      TEdge = class
      end;
      TCurve = class(TShape.TEdge)
      end;
  end;

implementation

function TGraph.TPass.Name: string;
begin
  Name := 'pass';
end;

end.
