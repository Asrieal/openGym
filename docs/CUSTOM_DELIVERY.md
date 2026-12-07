# openGym 定制开发与阿里云部署

## 分支和 PR

| 位置 | 用途 |
| --- | --- |
| `upstream/main` | 原项目 DuarteSantos8/openGym 的主分支 |
| `origin/main` | fork 的上游镜像，使用快进更新 |
| `origin/custom` | 定制和部署分支，接收功能 PR 与上游同步 PR |
| `feat/*`、`fix/*` | 从 `custom` 开出的短期工作分支 |

首次使用可检查 `git remote -v`，确保 `origin` 指向自己的 fork，`upstream` 指向原项目。以下命令以 Asrieal 的 fork 为例。

```bash
git switch custom
git pull --ff-only origin custom
git switch -c feat/my-change
# 修改代码并提交后
git push -u origin feat/my-change
gh pr create --repo Asrieal/openGym --base custom --head feat/my-change
```

PR 运行上游的 **Tests**（按变更选测）和 **Custom delivery** 的 Compose 配置检查。合并前检查 `tests-ok` 和 `delivery-config`。需要把可复用的改动贡献给上游时，从 `upstream/main` 创建单独分支，把对应提交带过去，再向 `DuarteSantos8/openGym:main` 提 PR，按 [上游贡献指南](../CONTRIBUTING.md) 办理 CLA。

## 同步上游

```bash
git fetch upstream main
git switch main
git merge --ff-only upstream/main
git push origin main

git switch custom
git pull --ff-only origin custom
git switch -c sync/upstream-YYYYMMDD
git merge --no-ff origin/main
git push -u origin HEAD
gh pr create --repo Asrieal/openGym --base custom --head "$(git branch --show-current)"
```

出现冲突时，在同步分支解决并提交。同步 PR 使用 **Create a merge commit**，以便 `custom` 记录已合入的上游提交，后续同步可从正确的共同祖先开始。

## GitHub 到 ECS

`custom` 更新后，工作流用上游的测试定义重新检查实际合并提交。通过后，工作流构建 Linux x86-64 的 API、Web 和 MCP 镜像，用 Compose 启动并验证 API 健康检查、MCP 的认证挑战和 OAuth 发现端点。带有 SHA-256 校验清单的发布包保存在工作流的 `opengym-release` artifact 中，有效期 14 天。Workbench 将 GitHub 的短期下载地址交给 ECS。ECS 下载并校验 artifact，再从本地加载镜像。

在 fork 的 GitHub 设置里完成一次配置。

1. 将默认分支设为 `custom`，将 `tests-ok` 和 `delivery-config` 设为合并前必需检查。保留 merge commit。
2. 建立 GitHub Actions 环境 `production`，部署分支只允许 `custom`。创建阿里云 RAM OIDC 身份提供商，发行者为 `https://token.actions.githubusercontent.com`，受众为 `sts.aliyuncs.com`。为专用 RAM 角色限制 `aud` 和 `sub`，本 fork 的 `sub` 为 `repo:Asrieal/openGym:environment:production`。Workbench 权限限定到目标 ECS，角色需能执行 Workbench 登录、命令和文件传输。开通 Workbench 服务关联角色属于阿里云账号的一次性配置。
3. 在 `production` 环境添加变量 `ALIBABA_OIDC_PROVIDER_ARN`、`ALIBABA_DEPLOY_ROLE_ARN`、`ECS_INSTANCE_ID`、`ECS_REGION`。`ECS_USER` 默认 `root`，可改成 Workbench 允许使用且具备部署目录和 Docker 权限的用户。
4. ECS 准备好后，将仓库级 Actions 变量 `OPENGYM_DEPLOY_ENABLED` 设置为 `true`，后续合并将自动部署。可在 **Custom delivery → Run workflow** 选择 `custom`、勾选 `deploy` 后手动发布同一分支。

### 阿里云管理员配置 OIDC

1. 在 RAM 控制台打开 **身份管理 → 身份提供商 → 角色 SSO → OIDC**。创建或复用 GitHub 提供商，颁发者 URL 填 `https://token.actions.githubusercontent.com`，客户端 ID 填 `sts.aliyuncs.com`。复制提供商 ARN。
2. 在 **身份管理 → 角色** 创建专用角色（例如 `opengym-github-production`）。用角色信任策略编辑器填入下列策略，将 `<OIDC_PROVIDER_ARN>` 替换为上一步的值。复制角色 ARN。

```json
{
  "Version": "1",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Federated": "<OIDC_PROVIDER_ARN>" },
      "Action": "sts:AssumeRole",
      "Condition": {
        "StringEquals": {
          "oidc:iss": ["https://token.actions.githubusercontent.com"],
          "oidc:aud": ["sts.aliyuncs.com"],
          "oidc:sub": ["repo:Asrieal/openGym:environment:production"]
        }
      }
    }
  ]
}
```

3. 将目标实例的 Workbench 登录和关闭会话权限授予该角色。参照阿里云 Workbench CLI 文档里的 `LoginECSInstance` 和 `EndSessions`。如果实例通过云助手建立会话，按官方文档补充 `ecs:DescribeCloudAssistantStatus` 和 `ecs:StartTerminalSession`；文件传输使用 Workbench 自带通道。现有 Workbench 服务关联角色可复用。
4. 把两个 ARN 填入 GitHub `production` 环境变量 `ALIBABA_OIDC_PROVIDER_ARN` 和 `ALIBABA_DEPLOY_ROLE_ARN`，再打开仓库级 `OPENGYM_DEPLOY_ENABLED`，从 `custom` 手动发起一次部署验证。GitHub 通过 OIDC 获取短期 STS 凭证。

参见 [阿里云 RAM 信任策略配置](https://www.alibabacloud.com/help/en/ram/user-guide/create-a-ram-role-for-a-trusted-idp) 和 [Workbench CLI 权限说明](https://www.alibabacloud.com/help/en/ecs/user-guide/install-and-configure-workbench-cli-credentials)。

### 手动通过 Workbench 发布

自动部署关闭时，可用本机已登录的 GitHub CLI 和 Workbench 交付一次成功运行的发布包。在 GitHub Actions 打开该运行，取得运行 ID 与提交 SHA，填入下面的占位符。

```bash
repo=Asrieal/openGym
run_id='<GITHUB_RUN_ID>'
revision='<GIT_COMMIT_SHA>'
read -r artifact_id artifact_digest <<< "$(gh api "repos/$repo/actions/runs/$run_id/artifacts" \
  --jq '.artifacts[] | select(.name == "opengym-release") | [.id,.digest] | @tsv')"
GITHUB_REPOSITORY="$repo" ECS_INSTANCE_ID=i-your-instance ECS_REGION=cn-hangzhou \
  bash deploy/alibaba/deliver.sh "$artifact_id" "$artifact_digest" "$revision"
```

相关文档见 [GitHub 环境](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)、[阿里云 OIDC Action](https://github.com/aliyun/configure-aliyun-credentials-action) 和 [Workbench CLI](https://www.alibabacloud.com/help/en/ecs/user-guide/install-and-configure-workbench-cli-credentials)。

## ECS 初次配置与运维

- 需要 Docker Engine、Docker Compose v2、Bash、curl、unzip 和 flock。ECS 需要能通过 HTTPS 下载 GitHub Actions artifact。将 [配置模板](../deploy/alibaba/app.env.example) 放到 `/opt/opengym/app.env`，权限为 `0600`。运行身份需要独立目录的写权限和 Docker 权限。
- Web 监听 `127.0.0.1:8080`。对外启用时，为自己的域名配置 HTTPS 反向代理，将流量转发至该地址，设置 `RP_ID=域名` 和 `ORIGIN=https://域名`。创建首个管理员时限制访问，创建后可设置 `INVITE_ONLY=1`。修改配置后可手动重新运行部署，使服务读取新配置。详见 [上游自托管指南](SELF_HOSTING.md)。
- MCP 容器通过 Compose 网络调用 API，不挂载训练数据，也不发布主机端口。通过同一个 Web 入口的 `/mcp` 使用 MCP，网页「设置 → 集成 → API 令牌」可创建按用途授权的令牌。公网连接器需要能访问正式 HTTPS 域名及其 OAuth 发现端点。详见 [MCP 连接指南](MCP_REMOTE.md)。
- 数据保存在 `/opt/opengym/data`。更新前短暂停止 API 并备份到 `/opt/opengym/backups`，如新版本启动或健康检查失败，重新启动上一版容器。手动切回上一版时，执行 `bash /opt/opengym/current/deploy.sh rollback`。切换镜像会保留当前用户数据。跨版本的数据兼容性需要单独核验，必要时按备份恢复流程处理。定期归档备份，清理镜像时保留 `current` 和 `previous` 对应的镜像。
- openGym 代码采用 AGPL，部署修改版时要按许可证向服务用户提供对应源代码。动作媒体有独立授权，个人非商业 fork 按上游说明保留原样和署名，参见 [上游许可说明](../README.md#license)。
