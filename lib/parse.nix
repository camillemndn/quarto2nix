# Split a .qmd document into prose segments and R cells, at evaluation time.
#
# Result:
#   {
#     segments = [ { text = "..."; } { cell = "<label>"; } ... ];
#     cells    = { <label> = { label; index; header; body; optionLines; codeLines; deps; }; };
#     order    = [ "<label>" ... ];   # cells in document order
#   }
#
# A cell is a fenced chunk whose header is ```{r}, ```{r <label>} or
# ```{r <label>, <options>}. Its label comes from the header, else from a
# `#| label:` option; a chunk without a label is an error. `#| dependson:`
# takes a label or a YAML flow list. A chunk of an engine other than R,
# mermaid, dot or ojs is an error.
{ lib }:

text:
let
  inherit (builtins) match head elemAt length;

  lines = lib.splitString "\n" text;

  isFenceClose = line: match "```[[:space:]]*" line != null;
  isOtherFenceOpen = line: match "```.*" line != null;

  # Chunk engines that run no code when the document is rendered.
  passiveEngines = [
    "mermaid"
    "dot"
    "ojs"
  ];

  # ```{r}, ```{r label}, ```{r label, opt = value}, ```{r, opt = value}:
  # null if the line is not an R chunk header, else [ label-or-null ].
  rHeader =
    line:
    let
      m = match "```\\{r([ ,][^}]*)?}[[:space:]]*" line;
      inner = if m == null || head m == null then "" else head m;
      first = lib.trim (head (lib.splitString "," (lib.removePrefix "," (lib.trim inner))));
      label = lib.removeSuffix "\"" (lib.removePrefix "\"" first);
    in
    if m == null then
      null
    else
      [ (if label == "" || lib.hasInfix "=" label then null else label) ];

  optionValue =
    key: optionLines:
    let
      hits = lib.filter (m: m != null) (
        map (l: match "#\\|[[:space:]]*${key}:[[:space:]]*(.*)" l) optionLines
      );
    in
    if hits == [ ] then null else head (head hits);

  parseLabelList =
    value:
    let
      stripped = lib.removeSuffix "]" (lib.removePrefix "[" (lib.trim value));
      unquote = s: lib.removeSuffix "\"" (lib.removePrefix "\"" (lib.trim s));
    in
    lib.filter (s: s != "") (map unquote (lib.splitString "," stripped));

  mkCell =
    index: headerLine: headerLabel: body:
    let
      optionLines = lib.filter (l: match "#\\|.*" l != null) body;
      codeLines = lib.filter (l: match "#\\|.*" l == null) body;
      optLabel = optionValue "label" optionLines;
      # knitr names its cache files after the label, so a chunk needs the
      # same label in the document and in the reduced documents.
      label =
        if headerLabel != null then
          headerLabel
        else if optLabel != null then
          lib.trim optLabel
        else
          throw "quarto2nix: R chunk ${toString (index + 1)} has no label: ${headerLine}";
      dependson = optionValue "dependson" optionLines;
    in
    {
      inherit
        label
        index
        optionLines
        codeLines
        body
        ;
      deps = if dependson == null then [ ] else parseLabelList dependson;
      header = headerLine;
    };

  # Fold over lines with a small state machine:
  #   mode = "text"  : prose, accumulated in `buf`
  #   mode = "cell"  : inside an R chunk, body in `buf`
  #   mode = "fence" : inside another fenced block, passed through as prose
  step =
    st: line:
    if st.mode == "cell" then
      if isFenceClose line then
        let
          cell = mkCell st.nCells st.headerLine st.header st.buf;
        in
        st
        // {
          mode = "text";
          buf = [ ];
          nCells = st.nCells + 1;
          segments = st.segments ++ [ { cell = cell.label; } ];
          cells = st.cells ++ [ cell ];
        }
      else
        st // { buf = st.buf ++ [ line ]; }
    else if st.mode == "fence" then
      st
      // {
        buf = st.buf ++ [ line ];
        mode = if isFenceClose line then "text" else "fence";
      }
    else
      let
        h = rHeader line;
      in
      if h != null then
        st
        // {
          mode = "cell";
          header = head h;
          headerLine = line;
          buf = [ ];
          segments = st.segments ++ [ { text = lib.concatStringsSep "\n" st.buf; } ];
        }
      else if match "```\\{r.*" line != null then
        throw "quarto2nix: unsupported R chunk header: ${line}"
      else if
        let
          engine = match "```\\{([A-Za-z][A-Za-z0-9_.-]*).*" line;
        in
        engine != null && !(lib.elem (head engine) passiveEngines)
      then
        throw "quarto2nix: chunk engine not supported (it would run at every render): ${line}"
      else if isOtherFenceOpen line && !(isFenceClose line) then
        st
        // {
          mode = "fence";
          buf = st.buf ++ [ line ];
        }
      else
        st // { buf = st.buf ++ [ line ]; };

  final = lib.foldl' step {
    mode = "text";
    header = null;
    headerLine = null;
    buf = [ ];
    nCells = 0;
    segments = [ ];
    cells = [ ];
  } lines;

  segments =
    if final.mode != "text" then
      throw "quarto2nix: unterminated fenced block at end of document"
    else
      final.segments ++ [ { text = lib.concatStringsSep "\n" final.buf; } ];

  cells = lib.listToAttrs (map (c: lib.nameValuePair c.label c) final.cells);

  order = map (c: c.label) final.cells;
in
assert lib.assertMsg (
  length order == length (lib.unique order)
) "quarto2nix: duplicate cell labels";
{
  inherit segments cells order;
}
