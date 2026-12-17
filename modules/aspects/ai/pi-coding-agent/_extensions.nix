{ inputs, mkExtension }:
[
  {
    rel = "footer.ts";
    src = extensions/footer.ts;
  }
  {
    rel = "pipelines";
    src = extensions/pipelines;
  }
  {
    rel = "plan-mode";
    src = extensions/plan-mode;
  }
  {
    rel = "nvim-edit/index.ts";
    src = extensions/nvim-edit/index.ts;
  }
  {
    rel = "security-guard.ts";
    src = extensions/security-guard.ts;
  }
  {
    rel = "ask-user-question.ts";
    src = extensions/ask-user-question.ts;
  }
  {
    rel = "db.ts";
    src = extensions/db.ts;
  }
  {
    rel = "ketch.ts";
    src = extensions/ketch.ts;
  }
  {
    rel = "codegraph.ts";
    src = extensions/codegraph.ts;
  }
  {
    rel = "quotas.ts";
    src = extensions/quotas.ts;
  }
  {
    rel = "tokens.ts";
    src = extensions/tokens.ts;
  }
  {
    rel = "session-name.ts";
    src = extensions/session-name.ts;
  }
  {
    rel = "terminal-title.ts";
    src = extensions/terminal-title.ts;
  }
  {
    rel = "project-skills.ts";
    src = extensions/project-skills.ts;
  }
  {
    rel = "pi-claude-code";
    src = mkExtension "pi-claude-code" inputs.pi-claude-code;
  }
  {
    rel = "pi-vim";
    src = mkExtension "pi-vim" inputs.pi-vim;
  }
]
