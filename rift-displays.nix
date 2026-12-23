# Display UUIDs for the Rift trial, keyed by the display's name as macOS reports it.
# Fill these in with `pwrift-displays` (it prints a ready-to-paste block), then rebuild.
#
# Rift only accepts per-display gap overrides keyed by UUID, so flake.nix turns
# each non-null entry that has gaps defined in riftDisplayGaps into a
# [settings.layout.gaps.per_display."<UUID>"] table in the generated rift.toml.
# Entries left null just get the global gaps.
{
  "Built-in Retina Display" = "37D8832A-2D66-02CA-B9F7-8F30A301B230";
  "LG Ultra HD" = "1989C0EC-7E1F-413C-B18D-6E9F0EB8C065";
  "LG UltraFine" = "BC38FCC6-0696-4342-8B63-84CABFDC396B";
  "RODE_RCV" = "8EE7FD97-AB3E-489C-AB7E-F1491ACA8C9C";
}
