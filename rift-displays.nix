# Display UUIDs for the Rift trial, keyed by the display's name as macOS reports it.
# Fill these in with `pwrift-displays` (it prints a ready-to-paste block), then rebuild.
#
# Rift only accepts per-display gap overrides keyed by UUID, so flake.nix turns
# each non-null entry that has gaps defined in riftDisplayGaps into a
# [settings.layout.gaps.per_display."<UUID>"] table in the generated rift.toml.
# Entries left null just get the global gaps.
{
  "Built-in Retina Display" = "37D8832A-2D66-02CA-B9F7-8F30A301B230";
  "LG Ultra HD" = null;
  "LG UltraFine" = null;
  "RODE_RCV" = null;
}
