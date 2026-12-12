# Promoting DataStage Projects with Git and GitHub Actions

This blog shows how to move DataStage work from development to production in a controlled way. You commit your development project to Git. After that, GitHub Actions checks the work in a CI project, then in a QA project, and finally updates the production project. People approve each step by merging a pull request.

If you use GitLab instead of GitHub, the flow is the same. Read this page for the idea, then follow [Using GitLab CI instead of GitHub Actions](#using-gitlab-ci-instead-of-github-actions) at the end.

## What it does

You commit your Dev project to the `Dev` branch. After that, each step starts the next one:

```mermaid
flowchart LR
    A[Dev project] -- you commit --> B[Dev branch]
    B -- push starts ci-stage --> C[CI project: pull, compile, validate]
    C -- all pass --> D[PR Dev to QA]
    D -- a person merges --> E[QA branch]
    E -- push starts qa-stage --> F[QA project: pull, compile, validate]
    F -- all pass --> G[PR QA to Prod]
    G -- a person merges --> H[Prod branch]
    H -- push starts prod-deploy --> I[Prod project: pull, compile, validate]
```

There are three GitHub Actions workflows. Each one runs one bash script:

- **`ci-stage`** starts when the `Dev` branch changes. It pulls `Dev` into the CI project, compiles it, and validates every flow and job. If all pass, it opens a pull request `Dev` to `QA`.
- **`qa-stage`** starts when the `QA` branch changes. It does the same in the QA project and opens a pull request `QA` to `Prod`.
- **`prod-deploy`** starts when the `Prod` branch changes. If **any job run is active in the Prod project**, it stops and changes nothing. Otherwise it pulls `Prod` into the Prod project, compiles, and validates.

If a step fails, the script stops there, no pull request is opened, and the workflow run shows as failed. The scripts never merge and never commit a project. You commit once, and people do the merges.

## What you need

- A DataStage on Cloud Pak for Data cluster, and four projects on it: your development project, and one each for `CI`, `QA` and `Prod`.
- A GitHub repository with at least one commit, and three branches in it: `Dev`, `QA` and `Prod`.
- A machine for the GitHub **self-hosted runner**. It must reach your cluster and GitHub, and it needs `bash`, `curl`, `jq` and `cpdctl` with the dsjob plugin.
- A GitHub token for the scripts.

## Setup for GitHub Actions, step by step

### Step 1: Create the repository and the three branches

1. In GitHub, create a repository, for example `datastage-projects`. Tick **Add a README file** so that it has a first commit.
2. Open the branch menu on the repository page, type `Dev` and choose **Create branch**. Repeat for `QA` and `Prod`.

### Step 2: Turn on Git integration in the four projects

Git integration connects a DataStage project to a Git repository. The project can then commit its assets to a branch and pull them back. You turn it on once for each of the four projects, all with the **same repository**. This is the short version. [Git Integration](GitIntegration.md) has the full details, the CLI commands and more screenshots.

First create a GitHub token for the projects: in GitHub, go to **Settings > Developer settings > Personal access tokens** and create a token that can read and write the repository contents.

Then, for each project:

1. Open the project and go to **Manage > DataStage > Git integration**.
2. Turn on **Enable Git integration**.
3. Choose the **Platform** (GitHub), paste the **Personal access token**, and enter the **Repository URL**, for example `https://github.com/<owner>/datastage-projects.git`.
4. Choose the **Branch**, and leave **Folder** empty.

![Git integration settings of a project](gitconfiguration.png)

Choose the branch like this:

| Project | Branch |
|---|---|
| Your development project | `Dev` |
| `CI` | `Dev` |
| `QA` | `QA` |
| `Prod` | `Prod` |

If you use a folder, use the same folder name in all four projects, and set the same name as `GIT_FOLDER` in step 5.

### Step 3: Prepare the runner machine

1. Install the tools if they are missing. Install them for the user that runs the runner.
   - `jq`: `brew install jq` on macOS, `sudo apt install jq` on Ubuntu or Debian, `sudo yum install jq` on Red Hat. `curl` is usually installed already.
   - `cpdctl` with the dsjob plugin: see the [dsjob documentation](https://github.com/IBM/DataStage/tree/main/dsjob).
2. Sign `cpdctl` in to your cluster once, and give the profile a name. The scripts do not sign in.

   ```bash
   cpdctl config profile set my-profile --url https://<your-cluster-url> --username <user> --apikey <api-key>
   ```

3. Check that it works:

   ```bash
   export CPDCTL_ENABLE_DSJOB=true
   cpdctl dsjob list-projects --profile my-profile
   ```

   You should see your four projects.
4. Install the GitHub runner. In your repository, go to **Settings > Actions > Runners > New self-hosted runner** and run the commands that GitHub shows. Then start it with `./run.sh`. The runner must be running when a workflow starts, or the job stays queued.

Anyone who can push to `Dev` can change the scripts that run on the runner, and the runner's profile can reach all four projects. If that is a concern, use a separate `cpdctl` profile and credential for Prod, and use it only in `prod-deploy`.

### Step 4: Add the token as a secret

The scripts open pull requests and read branches. They need a token for this, and it is separate from the token in step 2.

1. In GitHub, create a token. A classic token needs the `repo` scope. A fine-grained token needs read and write on **Pull requests** and read on **Contents**.
2. In the repository, go to **Settings > Secrets and variables > Actions > New repository secret**. Name it `GIT_TOKEN` and paste the token.

### Step 5: Get the files and edit them

The files are in the [scripts/gitpromotion](scripts/gitpromotion) folder. You edit only 4 of the 8 files.

```
EDIT these 4 files:
  ci/pipeline.env 
  workflows/ci-stage.yml
  workflows/qa-stage.yml
  workflows/prod-deploy.yml

DO NOT edit these 4 files (use them as they are):
  scripts/cicd/ci_stage.sh
  scripts/cicd/qa_stage.sh
  scripts/cicd/prod_deploy.sh
  scripts/cicd/lib/common.sh    -      shared functions
```

All the settings are in `pipeline.env` and the three workflow files, so the scripts need no change. Edit these two things:

**a. `ci/pipeline.env`** is the one settings file that all three scripts read. Set `GH_REPO` and check the rest:

```bash
GH_REPO="owner/name"                      # for example IBM/datastage-projects
GH_API="https://api.github.com"           # GitHub Enterprise: https://<host>/api/v3
GIT_FOLDER=""                             # the folder from step 2; empty = repo root

CI_PROJECT="CI";     CI_BRANCH="Dev"
QA_PROJECT="QA";     QA_BRANCH="QA"
PROD_PROJECT="Prod"; PROD_BRANCH="Prod"
```

**b. The three workflow files.** In each one, check these three lines. Leave every other line in the files as it is:

```yaml
    branches: [Dev]                       # your branch name; same as CI_BRANCH in ci/pipeline.env
    runs-on: [self-hosted]                # the labels of your runner
      CPDCTL_PROFILE: YOUR_CPDCTL_PROFILE # replace with the profile name from step 3
```

`ci-stage.yml` watches `Dev`, `qa-stage.yml` watches `QA` and `prod-deploy.yml` watches `Prod`. If your branches have other names, change them here and in `pipeline.env`. GitHub reads the `branches:` line before any script runs, so it cannot take the name from `pipeline.env`. If the two differ, nothing tells you.

### Step 6: Put the files on the branches

A workflow runs from the branch that was pushed. The scripts and `pipeline.env` are read from that same branch. The simplest way is to put all the files on each of the three branches. The extra workflow copies do nothing, because each workflow watches one branch only.

```bash
git clone https://github.com/<owner>/datastage-projects.git && cd datastage-projects
for b in Dev QA Prod; do
  git checkout $b
  mkdir -p .github/workflows
  cp /path/to/gitpromotion/workflows/{ci-stage,qa-stage,prod-deploy}.yml .github/workflows/
  cp -R /path/to/gitpromotion/ci /path/to/gitpromotion/scripts .
  git add .github ci scripts
  git commit -m "add promotion files [skip ci]"
  git push origin $b
done
```

Each push also carries the workflow file, so it would start a run on a branch that has no project yet. `[skip ci]` in the commit message prevents that. Do this before your first project commit.

## Run it

Commit your development project to the `Dev` branch. In the UI, press **Sync**, choose **Commit changes** and then **Commit**. From the CLI:

```bash
cpdctl dsjob git-commit --project Dev --repo datastage-projects --branch Dev --commit-message "my change"
```

![Sync and commit changes](gitbulkcommit.png)

This is the only commit you make. The push to `Dev` starts `ci-stage`. Watch it in the **Actions** tab of your repository. This is the log of a CI run (the project and job names are from our test project):

```
15:30:14 [INFO ] checking Dev at 6ea0722a5700ab6c34fcfd77c35041ccac16704d
15:30:14 [STEP ] CI <- branch Dev
15:30:27 [PASS ] pull Dev -> CI: 1 imported, 0 failed
15:30:29 [PASS ] compile CI: 0 errors
15:30:31 [PASS ] validate-flow: 1 flow(s) OK
15:30:33 [PASS ] validate-job: 1 job(s) OK
15:30:35 [PASS ] opened PR #23 Dev -> QA: https://github.com/<owner>/<repo>/pull/23
```

Open the pull request and review it. Merge it only if the checks passed. When you **merge** it, the push to `QA` starts `qa-stage`, which does the same in the QA project and opens a pull request `QA` to `Prod`. Merge that one the same way, only if the checks passed. Merging it starts `prod-deploy`:

```
15:33:33 [STEP ] running jobs in Prod
15:33:39 [PASS ] no job is running in Prod
15:33:40 [INFO ] deploying Prod at 125c70c2aa7aa4f5915097f292e077299a7f61c3
15:33:40 [STEP ] Prod <- branch Prod
15:33:53 [PASS ] pull Prod -> Prod: 1 imported, 0 failed
15:33:55 [PASS ] compile Prod: 0 errors
15:33:57 [PASS ] validate-flow: 1 flow(s) OK
15:33:58 [PASS ] validate-job: 1 job(s) OK
15:33:58 [PASS ] Prod updated at 125c70c
```

If a pull request for the same branches is already open, the script reuses it instead of opening another. If the target branch already contains everything, it says `nothing to promote` and opens nothing.

#### Prod and running jobs

Before `prod-deploy` changes anything in Prod, it asks `cpdctl dsjob list-active-runs --project Prod`. If any run is active, it stops:

```
[STEP ] running jobs in Prod
[FAIL ] 1 job run(s) are running in Prod; promotion stopped, nothing was changed. Run it again when they finish.
```

Nothing is pulled or compiled. When the jobs finish, re-run the failed workflow from the **Actions** tab.

## Troubleshooting

- **The workflow never starts.** Check that the `branches:` line matches your branch name, and that the workflow file is on that branch under `.github/workflows/`.
- **The workflow stays queued.** The runner is not running. Start it (`./run.sh`) and the job picks up.
- **`'jq' is not installed or not on PATH`.** Install `jq` for the user that runs the runner. A runner started as a service may not have the same `PATH` as your shell.
- **Sign-in fails at the start with a DNS or EOF error.** This is a network problem between the runner and the cluster. Re-run the workflow.
- **`git-pull` stops with `operation will delete ALL project assets`.** The branch has no content, or `GIT_FOLDER` points to the wrong folder. Check the repository, branch and folder, and commit the Dev project to `Dev` first. This is blocked on purpose, so the project is not emptied.
- **A run shows `0 imported`.** The branch is empty, or `GIT_FOLDER` is not the folder you used in step 2.
- **`<branch> moved during the checks`.** Someone pushed to the branch while the checks ran, so the result belongs to an older commit. Open the workflow run for the newest push in the **Actions** tab. Do not re-run the old run, because a re-run keeps the old commit.
- **`cannot open PR`.** Check that `GIT_TOKEN` can create pull requests in `GH_REPO`, and that the `GH_API` URL is right for your GitHub.

## Good to know

- Anyone who can push to the three branches can run code on your runner and use `GIT_TOKEN`. In GitHub, protect `QA` and `Prod` so that a pull request and a review are required.
- There is no rollback, no schedule handling and no change window in these scripts. Prod is protected by the pull request review and the running-jobs check.
- Parameter sets and other settings that differ per environment are not changed by the scripts. Handle them with your usual process before the pull.
- The output formats the scripts read were checked against `cpdctl` 1.10.50. Other versions may print differently.

## Using GitLab CI instead of GitHub Actions

The flow, the `cpdctl` commands and the checks are the same. Only the Git host parts change:

- GitLab has **merge requests** where GitHub has pull requests. The scripts open a merge request `Dev` to `QA`, then `QA` to `Prod`.
- One file, `.gitlab-ci.yml`, with three jobs, replaces the three GitHub workflow files.
- The scripts that talk to GitLab are in `scripts/gitlab`. The settings file is `ci/pipeline.gitlab.env`.

## GitLab steps

**1. Repository and branches.** In GitLab, create a project and give it a first commit. Then create the branches `Dev`, `QA` and `Prod`.

**2. Git integration in the four projects.** Do [step 2](#step-2-turn-on-git-integration-in-the-four-projects) above, with these changes:

- **Platform:** GitLab.
- **Personal access token:** a GitLab token with read and write access to the repository.
- **Repository URL:** for example `https://gitlab.com/<group>/<project>.git`.

Use the same branch for each project as in the table above. If you prefer the CLI to the UI, `git-configure` does the same with `--git-provider gitlab`. See [Git Integration](GitIntegration.md) for the options.

**3. Runner machine.** Prepare the machine as in [step 3](#step-3-prepare-the-runner-machine) above (tools, signed-in `cpdctl` profile, check with `list-projects`). Then install the GitLab runner:

1. In the project, go to **Settings > CI/CD > Runners > New project runner**. Under **Tags**, enter `datastage`. Create the runner and copy the token that starts with `glrt-`.
2. Install the [GitLab Runner](https://docs.gitlab.com/runner/install/) and register it with the shell executor:

   ```bash
   gitlab-runner register --non-interactive --url https://gitlab.com/ --token glrt-... --executor shell
   ```

   Do not pass `--tag-list`, `--locked` or `--run-untagged`. A runner made in the UI keeps those settings in GitLab, and registration fails if you set them here.
3. A shell runner does not load your shell profile. If `cpdctl` or `jq` is not in a standard folder, add `--env "PATH=/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"`, with the folders that hold them. If your `cpdctl` setup uses an encryption key file, add `--env "CPDCTL_ENCRYPTION_KEY_PATH=<path>"` too.
4. Start it with `gitlab-runner run` and keep it running. If it is not running, the job waits for ever and shows no log.

**4. Token as a CI/CD variable.** The scripts read branches and open merge requests, so they need a GitLab token.

&emsp;**4.1** In the project, go to **Settings > Access tokens**. Create a token with the role **Maintainer**, the scope **api** and an expiry date. Copy it. It starts with `glpat-`.

&emsp;**4.2** Go to **Settings > CI/CD > Variables > Add variable**. Name it `GIT_TOKEN` and paste the token. Turn **Mask variable** on. Leave **Protect variable** off. A protected variable is only given to protected branches, so on a normal branch the job would say `GIT_TOKEN is not set`.

**5. Get the files and edit them.** You edit 2 files:

```
EDIT these 2 files:
  ci/pipeline.gitlab.env
  workflows/gitlab-ci.yml

DO NOT edit these 4 files (use them as they are):
  scripts/gitlab/ci_stage.sh
  scripts/gitlab/qa_stage.sh
  scripts/gitlab/prod_deploy.sh
  scripts/gitlab/lib/common.sh
```

In `ci/pipeline.gitlab.env`, set `GL_REPO` and check the rest:

```bash
GL_REPO="group/project"                   # subgroups allowed: group/subgroup/project
GL_API="https://gitlab.com/api/v4"        # self-managed GitLab: https://<host>/api/v4
GIT_FOLDER=""                             # the folder from step 2; empty = repo root

CI_PROJECT="CI";     CI_BRANCH="Dev"
QA_PROJECT="QA";     QA_BRANCH="QA"
PROD_PROJECT="Prod"; PROD_BRANCH="Prod"
```

In `workflows/gitlab-ci.yml`, check these lines. Leave the rest as it is:

```yaml
  CPDCTL_PROFILE: "YOUR_CPDCTL_PROFILE"   # replace with the profile name from step 3
  tags: [datastage]                       # the tag you gave the runner
  - if: '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "Dev"'   # your branch name; same in pipeline.gitlab.env
```

The `rules:` line is in each of the three jobs: `Dev` for `ci-stage`, `QA` for `qa-stage` and `Prod` for `prod-deploy`.

All three jobs share one lock, `resource_group: datastage`. Only one of them runs at a time.

**6. Put the files on the branches.** GitLab reads `.gitlab-ci.yml` from the branch that was pushed, so put the files on all three branches. The GitLab file must be named `.gitlab-ci.yml` and sit at the root of the repository.

```bash
git clone https://gitlab.com/<group>/<project>.git && cd <project>
for b in Dev QA Prod; do
  git checkout $b
  cp /path/to/gitpromotion/workflows/gitlab-ci.yml .gitlab-ci.yml
  mkdir -p ci scripts
  cp /path/to/gitpromotion/ci/pipeline.gitlab.env ci/
  cp -R /path/to/gitpromotion/scripts/gitlab scripts/
  git add .gitlab-ci.yml ci scripts
  git commit -m "add promotion files [skip ci]"
  git push origin $b
done
```

`[skip ci]` in the commit message stops these pushes from starting a pipeline. Do this before your first project commit.

### Run it on GitLab

Commit your development project to the `Dev` branch, as in [Run it](#run-it) above. The push starts `ci-stage`. Watch it in **Build > Pipelines**. This is the log of a CI run (the project and names are from our test project):

```
12:16:37 [INFO ] checking Dev at f7a0b06d7a2bba35f29647e52b8c286b6f73b483
12:16:37 [STEP ] CI <- branch Dev
12:16:57 [PASS ] pull Dev -> CI: 1 imported, 0 failed
12:17:02 [PASS ] compile CI: 0 errors
12:17:11 [PASS ] validate-flow: 1 flow(s) OK
12:17:11 [PASS ] validate-job: 0 job(s) OK
12:17:13 [PASS ] opened MR !1 Dev -> QA: https://gitlab.com/<group>/<project>/-/merge_requests/1
```

Open the merge request from the link, or from **Merge requests** in the project. Merge it only if the checks passed. The merge is a push to `QA`, so `qa-stage` starts and opens a merge request `QA` to `Prod`. Merge that one the same way. It starts `prod-deploy`:

```
12:24:39 [STEP ] running jobs in Prod
12:24:43 [PASS ] no job is running in Prod
12:24:44 [INFO ] deploying Prod at f273737f6078191ff45f3e184ea117ef2f96ec29
12:24:44 [STEP ] Prod <- branch Prod
12:25:02 [PASS ] pull Prod -> Prod: 1 imported, 0 failed
12:25:06 [PASS ] compile Prod: 0 errors
12:25:15 [PASS ] validate-flow: 1 flow(s) OK
12:25:15 [PASS ] validate-job: 0 job(s) OK
12:25:15 [PASS ] Prod updated at f273737
```

If a merge request for the same branches is already open, the script reuses it. If the target branch already has everything, it says `nothing to promote`. Before it changes Prod, `prod-deploy` stops if any job run is active, as described in [Prod and running jobs](#prod-and-running-jobs). To run it again after the jobs finish, open the job in **Build > Jobs** and select **Retry**.

### GitLab troubleshooting

- **The job stays Pending or shows no log.** The runner is not running, or its tag does not match. Start `gitlab-runner run`. The runner needs the tag `datastage`, the same as in `.gitlab-ci.yml`.

### Good to know on GitLab

- Anyone who can push to the three branches can run code on your runner and use `GIT_TOKEN`. In GitLab, protect `QA` and `Prod` so that a merge request and approval are required.
- A project token is limited to one project, so it is safer than a personal token. It stops working on its expiry date.
- The token can read branches and open merge requests, so use the lowest role your project allows and set an expiry date.
- The [Good to know](#good-to-know) list above applies as it is.
