# GitHub Actions Deploy Implementation Plan

**Goal:** Build and publish two SHA-tagged images on GitHub and deploy them to existing Dhost with verified rollback.
**Architecture:** Hosted Actions build and test; fixed root-owned server script accepts a SHA from a restricted SSH key. Image-only Compose reuses existing application, database and proxy networks.
**Tech Stack:** GitHub Actions, GHCR, Docker Compose, Bash, Node.js.
**Spec:** ../specs/2026-12-15-github-actions-deploy-design.md (approved).

## Global Constraints

- PostgreSQL, application secrets and data remain on Dhost; no migrations or pipeline runs during deployment.
- Preserve existing project name and container names. Pin production images by digest after resolving a full SHA tag.
- User executes server commands; no direct server SSH by the agent.

## Review Focus

- Reject malformed SSH commands before any Docker mutation.
- Download both images before switching; pull failure leaves old application running.
- Preserve previous image IDs on first migration; verify rollback and return nonzero after failed deploy.
- Never include .env in image contexts or checkout credentials in shipped files.
- Concurrent/stale deployments and public image access must be checked.

## Tasks

- [ ] Server deployment: add deploy/compose.actions.yml, deploy/deploy.sh, deploy/bootstrap.sh and failure-path tests. Verify shell syntax, input rejection, failed pull, failed health, rollback and initial missing baseline.
- [ ] Actions: PR tests/builds; main/manual build-publish-deploy, pinned actions, least privilege and concurrency. Check syntax and build contexts; run backend tests and frontend build/audit.
- [ ] Delivery: update DEPLOY.md, create PR, run GitHub CI, prepare restricted deploy key/bootstrap instructions. Merge and production run only after server installation and access are verified.

Implementation will proceed in this session. A separate review will inspect deployment failure handling and workflow permissions before delivery.
