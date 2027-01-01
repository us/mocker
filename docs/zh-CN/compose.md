# Docker Compose 指南

Mocker 支持 Docker Compose v2 语法，让您通过单个 YAML 文件定义和运行多容器应用。

## 目录

- [Compose 文件格式](#compose-文件格式)
- [服务定义](#服务定义)
- [网络配置](#网络配置)
- [卷配置](#卷配置)
- [依赖顺序](#依赖顺序)
- [环境变量](#环境变量)
- [端口映射](#端口映射)
- [构建配置](#构建配置)
- [命令参考](#命令参考)
- [项目命名规则](#项目命名规则)
- [完整示例](#完整示例)

## Compose 文件格式

Mocker 读取标准的 `docker-compose.yml` / `docker-compose.yaml` 文件。

```yaml
version: "3.8"   # 可选，仅作说明用途

services:
  <服务名>:
    image: <镜像引用>
    # 或
    build: <构建上下文路径>
    # ... 其他服务配置

networks:
  <网络名>:
    driver: bridge      # 可选
    external: true      # 已在别处创建：只接入，不创建也不删除
    name: <实际名称>     # 直接使用该名称，不加项目名前缀

volumes:
  <卷名>:
    driver: local       # 可选
    external: true      # 同上：不由本项目创建或删除
    name: <实际名称>
```

未声明 `networks:` 的服务会接入项目专属的 `<项目名>-default` 网络，因此不同项目之间
彼此隔离。服务会接入它列出的所有网络，只有共享同一网络的服务才能互相访问；第一个网络承载默认路由
（`networks:` 使用映射写法时按名称排序取第一个）。已在 `container` 1.5.0 上验证；较旧的运行时可能无法让容器同时接入两个网络。

## 服务定义

每个服务定义一种容器类型，支持以下字段：

```yaml
services:
  myservice:
    image: nginx:latest           # 使用的镜像
    build: ./app                  # 或从 Dockerfile 构建
    command: ["sh", "-c", "..."]  # 覆盖 CMD（数组或字符串）
    ports:
      - "8080:80"
    environment:
      - KEY=value                 # 列表形式
      KEY2: value2                # 映射形式
    volumes:
      - named-vol:/data
      - ./host/path:/container/path
      - ./config.yml:/app/config.yml:ro
    networks:
      - frontend
      - backend
    depends_on:
      - db                        # 列表形式
    restart: always               # no | always | on-failure | unless-stopped
    labels:
      app: myservice
      env: production
```

### 构建配置

```yaml
services:
  app:
    build:
      context: ./app
      dockerfile: Dockerfile.prod
```

简写形式：

```yaml
services:
  app:
    build: ./app   # 使用 ./app/Dockerfile
```

## 网络配置

定义自定义网络用于容器间通信：

```yaml
networks:
  frontend:
    driver: bridge

  backend:
    driver: bridge

  # 最简形式（使用默认值）
  internal:
```

处于同一网络的服务可以通过服务名互相访问。

## 卷配置

定义命名卷用于持久化数据：

```yaml
volumes:
  db-data:
    driver: local

  app-uploads:
```

在服务中引用：

```yaml
services:
  db:
    image: postgres:15
    environment:
      POSTGRES_PASSWORD: secret
      PGDATA: /var/lib/postgresql/data/pgdata
    volumes:
      - db-data:/var/lib/postgresql/data
```

新建的原生卷并不是空的：其中有文件系统自带的 `lost+found` 目录，而 Postgres 拒绝在非空目录中初始化数据库。因此请像上面那样把 `PGDATA` 指向挂载点下的子目录。仅对新数据库这样设置：已有的数据库会留在原位置，旁边会另外启动一个空数据库。

卷名为 `<项目>-<卷名>`。只被一个服务挂载的卷是 `container` 运行时的原生卷（ext4 镜像，可 `chown`，同一时间只能挂载到一个运行中的容器）；被多个服务挂载的卷会创建为共享目录 `~/.mocker/volumes/<项目>-<卷名>/_data`，容器内不能 `chown`。早期版本创建的卷仍为目录，照常可用。

## 依赖顺序

使用 `depends_on` 控制启动顺序。Mocker 执行拓扑排序，按依赖顺序启动服务：

```yaml
services:
  web:
    depends_on:
      - api

  api:
    depends_on:
      - db
      - cache

  db:
    image: postgres:15

  cache:
    image: redis:alpine
```

启动顺序：`db` + `cache`（并行） → `api` → `web`

### 扩展 depends_on 语法（条件）

```yaml
services:
  api:
    depends_on:
      db:
        condition: service_started
```

## 环境变量

### 列表形式

```yaml
environment:
  - NODE_ENV=production
  - PORT=3000
  - DB_HOST=db
```

### 映射形式

```yaml
environment:
  NODE_ENV: production
  PORT: "3000"
  DB_HOST: db
```

### 变量插值

引用 Shell 环境变量：

```yaml
environment:
  - API_KEY=${MY_API_KEY}
```

规则与 `docker compose` 相同：支持 `$NAME`、`${NAME:-默认值}`、`${NAME:?错误信息}`、
`${NAME:+文本}`，`$$` 表示一个普通的 `$`。变量只在值中生效，不在键中生效。
在 `.env` 中，含有普通 `$` 的值请用单引号括起来。

## 端口映射

```yaml
ports:
  - "8080:80"               # 主机:容器（TCP）
  - "8443:443/tcp"          # 显式 TCP
  - "5353:53/udp"           # UDP
  - "127.0.0.1:6379:6379"   # 绑定到指定主机 IP
```

## 构建配置

```yaml
services:
  app:
    build:
      context: .
      dockerfile: Dockerfile
    image: myapp:latest   # 为构建的镜像打标签
```

## 命令参考

### 启动服务

```bash
# 后台启动所有服务
mocker compose up -d

# 使用非默认文件
mocker compose -f docker-compose.prod.yml up -d

# 指定项目名称
mocker compose -p myproject up -d
```

### 查看状态

```bash
mocker compose ps
```

```
NAME              IMAGE         SERVICE   STATUS
myapp-db-1        postgres:15   db        Up 2 minutes
myapp-api-1       node:20       api       Up 2 minutes
myapp-web-1       nginx:1.25    web       Up 2 minutes
```

### 查看日志

```bash
# 所有服务的日志
mocker compose logs

# 指定服务的日志
mocker compose logs api

# 持续跟踪日志
mocker compose logs --follow api
```

### 重启服务

```bash
# 重启所有服务
mocker compose restart

# 重启指定服务
mocker compose restart api
```

### 停止并清理

```bash
mocker compose down
```

```
[+] Running 6/6
 ✔ Container myapp-web-1    Stopped
 ✔ Container myapp-web-1    Removed
 ✔ Container myapp-api-1    Stopped
 ✔ Container myapp-api-1    Removed
 ✔ Container myapp-db-1     Stopped
 ✔ Container myapp-db-1     Removed
 ✔ Network myapp-frontend   Removed
 ✔ Network myapp-backend    Removed
```

> 命名卷在 `compose down` 时**不会**被删除。如需删除，请使用 `volume rm` 命令。

## 项目命名规则

容器和资源名称遵循 Docker Compose v2 规范：

```
<项目名>-<服务名>-<编号>
```

示例：
- 项目 `myapp`，服务 `web` → 容器 `myapp-web-1`
- 项目 `myapp`，网络 `frontend` → `myapp-frontend`
- 项目 `myapp`，卷 `pgdata` → `myapp-pgdata`

项目名按以下顺序解析，取第一个匹配项：

1. `-p` / `--project-name`
2. 环境变量 `COMPOSE_PROJECT_NAME`
3. 项目目录下 `.env` 中的 `COMPOSE_PROJECT_NAME`
4. Compose 文件顶层的 `name:`
5. 项目目录名

解析结果会转为小写，`[a-z0-9_-]` 之外的字符会替换为连字符。`mocker compose config`
会打印解析后的项目名，文件中也可以用 `${COMPOSE_PROJECT_NAME}` 读回该值。
如果目录名不含任何 a 到 z 的字母或数字，mocker 会像 Docker 一样报错并停止，请用上面的其他方式指定项目名。
旧版本在这种情况下使用 `default`，用 `-p default` 仍可访问当时启动的容器。

```bash
# 文件位于 /home/user/myapp/docker-compose.yml
# 项目名：myapp
mocker compose up -d

# 覆盖项目名
mocker compose -p staging up -d
```

## 完整示例

### Web + API + 数据库

```yaml
version: "3.8"

services:
  web:
    image: nginx:1.25
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./nginx.conf:/etc/nginx/nginx.conf:ro
    depends_on:
      - api
    networks:
      - public

  api:
    image: myapp:latest
    environment:
      - DATABASE_URL=postgres://user:pass@db:5432/myapp
      - REDIS_URL=redis://cache:6379
    depends_on:
      - db
      - cache
    networks:
      - public
      - private

  db:
    image: postgres:15
    environment:
      POSTGRES_USER: user
      POSTGRES_PASSWORD: pass
      POSTGRES_DB: myapp
      PGDATA: /var/lib/postgresql/data/pgdata
    volumes:
      - pgdata:/var/lib/postgresql/data
    networks:
      - private

  cache:
    image: redis:alpine
    networks:
      - private

networks:
  public:
  private:

volumes:
  pgdata:
```

### 最简单服务配置

```yaml
version: "3.8"
services:
  app:
    image: myapp:latest
    ports:
      - "8080:8080"
    environment:
      - PORT=8080
```

```bash
mocker compose up -d
mocker compose logs --follow app
mocker compose down
```
