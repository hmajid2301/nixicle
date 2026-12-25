{
  lib,
  inputs,
  python312Packages,
  ...
}:
python312Packages.buildPythonApplication rec {
  pname = "claude-swap";
  version = "1.8.0";

  src = inputs.claude-swap;

  pyproject = true;

  build-system = with python312Packages; [ hatchling ];

  dependencies = with python312Packages; [
    textual
    truststore
  ];

  pythonImportsCheck = [ "claude_swap" ];

  meta = {
    description = "Multi-account switcher for Claude Code";
    homepage = "https://github.com/realiti4/claude-swap";
    license = lib.licenses.mit;
    mainProgram = "cswap";
  };
}
