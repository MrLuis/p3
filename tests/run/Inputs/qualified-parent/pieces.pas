program pieces;

uses Acme.Kit;

type
  TPieces = partial class(TGraph.TPass)
    type
      TItem = class
      end;
  end;
  TPieces = partial class
    type
      TMore = class(TPieces.TItem)
      end;
  end;

begin
  writeln(TPieces.ClassParent.ClassName, ' ', TPieces.TMore.ClassParent.ClassName);
end.
