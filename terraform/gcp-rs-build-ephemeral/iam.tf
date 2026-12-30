# No service account is attached to the ephemeral build VM.
# The instance uses the default Compute Engine service account with no
# scopes granted by this stack. The build needs no GCP APIs at all:
# sources arrive over the authenticated gcloud SSH channel and the OCI
# archive leaves the same way. Nothing here edits project IAM.
#
# (Kept as a placeholder so reviewers see the decision explicitly.
#  Delete this file if a future stack genuinely needs an SA.)
