# Changelog

All notable changes to Mocker are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

### ⚠ BREAKING CHANGES

* **image inspect:** `mocker image inspect` and `mocker inspect --type=image` now return Docker-compatible `ImageInspect` JSON arrays with PascalCase keys instead of the previous lowercase `ImageInfo` object shape.
* **MockerKit:** `ImageManager.inspect(_:platform:)` returns `ImageInspect` instead of `ImageInfo`.

## [0.9.11](https://github.com/us/mocker/compare/v0.9.10...v0.9.11) (2027-01-02)


### Features

* **compose:** pass cap_add, cap_drop, init and ulimits ([3626b57](https://github.com/us/mocker/commit/3626b574a12ce3673534b224c2720b4d855cbef8))
* **compose:** run a one-off from the service definition ([c59c5f9](https://github.com/us/mocker/commit/c59c5f967e8e44736425e184d466c5cd953efb2d))
* **compose:** select services by profiles ([4889deb](https://github.com/us/mocker/commit/4889deb8fb1df4dca30d116538be889cbb79a24b))
* **compose:** wait for a healthy dependency ([c4d013e](https://github.com/us/mocker/commit/c4d013e7ab7ed180866ef2fa9a8ce6656c376844))
* make container prune remove the stopped containers ([62458f3](https://github.com/us/mocker/commit/62458f3d8f8a37a1ea9aa72267c2a49e84c955a1))
* **run:** mount what --mount names ([a5db575](https://github.com/us/mocker/commit/a5db575766bf14b24e1a01333aba239f01d347a6))
* **run:** pass security and resource options to the runtime ([4d609be](https://github.com/us/mocker/commit/4d609be4150350ff20a26f1d6e44e1bbd4aed3ef))


### Bug Fixes

* act only on the container that was named ([dbf91d1](https://github.com/us/mocker/commit/dbf91d1c5743c634a91f62774dd03d26f8164dfc))
* **compose:** ask for a project name when the folder gives none ([8556b83](https://github.com/us/mocker/commit/8556b833af108a18329667f3c1970c7e8f8efdaf))
* **compose:** create containers without starting them ([8de80a4](https://github.com/us/mocker/commit/8de80a455a9fecc7b61223941d997825e845dbb1))
* **compose:** escape control characters in config output ([6e4dcb1](https://github.com/us/mocker/commit/6e4dcb194521a032061eca123a80e3e9ab1ae8da))
* **compose:** fail up when a container cannot be replaced ([316e53c](https://github.com/us/mocker/commit/316e53cbd07d7032cc66b423b70c9fcb46d6e66e))
* **compose:** fill in variables by the rules of docker compose ([935b7d4](https://github.com/us/mocker/commit/935b7d4fe15042ded6ebdb42beef6501153bdbd6))
* **compose:** keep numbers, empty values and paths in config output ([4558051](https://github.com/us/mocker/commit/4558051f213e88b8fd06682fb06cf8fe8d39e218))
* **compose:** keep rm to the services of the given file ([181c3b5](https://github.com/us/mocker/commit/181c3b5474bf2cc7d5a75afb878d76ae0e74a3f9))
* **compose:** keep the data when a volume is declared late ([2a714a5](https://github.com/us/mocker/commit/2a714a5eb52e5eaf62d92564ed39c517e7bad8ef))
* **compose:** match an image written with its docker.io name ([e906815](https://github.com/us/mocker/commit/e90681588e6cd84c5863dcefebc4aded0411dd19))
* **compose:** merge files by docker compose rules, read env_file and user ([3c75a63](https://github.com/us/mocker/commit/3c75a63d84edc29e6e342f2d1db88cd540a0b572))
* **compose:** name the keys that have no effect ([dc1e9d1](https://github.com/us/mocker/commit/dc1e9d1e01b586f2db37c37101af576302405158))
* **compose:** never drop a volume entry without a word ([604a494](https://github.com/us/mocker/commit/604a4943f66a3fb08e72a05cbdf413de121461c6))
* **compose:** prepare images and config before removing containers ([a53378b](https://github.com/us/mocker/commit/a53378b4f5e26b3e9737e106da48a900c99940a2))
* **compose:** print the whole file in config and check it like up ([b516ad6](https://github.com/us/mocker/commit/b516ad6b8cace85f35f99d018b8be5b851ed263c))
* **compose:** read values the way docker compose does ([909d3c8](https://github.com/us/mocker/commit/909d3c8cd8561cef3245d3a504d3eb0669b873c0))
* **compose:** refuse --abort-on-container-failure ([89b044e](https://github.com/us/mocker/commit/89b044e99c881448dc2acfec88850c0c138f4746))
* **compose:** refuse --exit-code-from and --abort-on-container-exit ([949d2d6](https://github.com/us/mocker/commit/949d2d6f4cf966e942c6ae14f4b40fd02ac11d22))
* **compose:** remove only the containers that were asked for ([64107af](https://github.com/us/mocker/commit/64107aff73c7ba7d8752dead51b3962ec0399e11))
* **compose:** replace a container whose image changed ([0b36af7](https://github.com/us/mocker/commit/0b36af7943a46442d92b13c9066e4488e17e4bdb))
* **compose:** report a failed start and refresh service names ([5496e13](https://github.com/us/mocker/commit/5496e1318c05f6f915d0d3096bbd92e0b07e46e7))
* **compose:** restart the other services when one does not start ([039c497](https://github.com/us/mocker/commit/039c497523d2aaa779b963b9368ed64248533e62))
* **compose:** stop warning that env_file and user are ignored ([e1cca96](https://github.com/us/mocker/commit/e1cca96b4245aab4dfb52976acbec19871d8698a))
* **compose:** take -f after logs and rm as follow and force ([0325062](https://github.com/us/mocker/commit/03250629e1a89de374a044e0177d919f9c81d611))
* **compose:** take no name from a file that only repeats the missing one ([0b209f4](https://github.com/us/mocker/commit/0b209f481e1b34cc7b3e3e0f82bc6379e299fbaf))
* **compose:** wait before removing, and go on without a healthcheck ([c1f984a](https://github.com/us/mocker/commit/c1f984ac343ae83485452318d816984297b16b0c))
* **compose:** warn only about options that really do nothing ([88afee7](https://github.com/us/mocker/commit/88afee7b229917d06933650c43f407e92dacfe1d))
* **compose:** write service names after a start that failed ([4c6a809](https://github.com/us/mocker/commit/4c6a809fbc8c895f8b345670137b9a4d0802fb1b))
* **compose:** write service names as root ([4f497d8](https://github.com/us/mocker/commit/4f497d8772e2adc7590b8e984234d5490bc167b6))
* go on after a name that fails, as docker does ([a3f3b6c](https://github.com/us/mocker/commit/a3f3b6c8db9edf0ceb814eac361c8ead4ea83bef))
* go on after a refused delete and report it at the end ([d37f4df](https://github.com/us/mocker/commit/d37f4df846bd7656eb0110b895535495a86df226))
* **info:** name the architecture as docker info does ([3c6a610](https://github.com/us/mocker/commit/3c6a6107a17b86ad1babce8f441fab294e8701f0))
* **list:** read --format and --filter of the lists as Docker does ([b104e3c](https://github.com/us/mocker/commit/b104e3c8f2efd991fd631a01517a354751582997))
* **list:** try a name filter on the plain name only ([84faa7f](https://github.com/us/mocker/commit/84faa7f30b7c3b7ecf24eaaca2486f77f7c518ca))
* **logs:** end with an error when the runtime refuses the logs ([394d7e7](https://github.com/us/mocker/commit/394d7e79498fd9e6609a03cdf216985f34778390))
* **logs:** keep blank lines and take --tail in compose logs ([45cd439](https://github.com/us/mocker/commit/45cd43936b31552ca63fe3ebd406b6dae73d285d))
* pass the signal and timeout of kill, stop and restart on ([dac4f0f](https://github.com/us/mocker/commit/dac4f0f75471ae43158c8609cf214c50cb42b6fa))
* **port:** show the address a port is really bound to ([534b81e](https://github.com/us/mocker/commit/534b81ef39e69ae029b23b0207fa5eb94f9ce007))
* **pull:** ask the registry also when the image is here ([22545b7](https://github.com/us/mocker/commit/22545b79f377f00ad39ec4883411e4c7ae70d407))
* read memory sizes such as 512mb, and refuse invalid ones ([04ce924](https://github.com/us/mocker/commit/04ce924e8c9ed8ac98c2415027c493291426eda4))
* **rm:** import Foundation for the message on stderr ([21a7a53](https://github.com/us/mocker/commit/21a7a53181b381cf3acc61a645a2364b4b07b46a))
* **rm:** keep the record of a container the runtime did not delete ([2dc9beb](https://github.com/us/mocker/commit/2dc9beb742cc4db1d9d300c3d1f3db7ce96a381e))
* **run:** forget a detached --rm container once it has exited ([8a17b59](https://github.com/us/mocker/commit/8a17b59d2f520dd21885840fe5e0191ac3353ce4))
* **run:** never take the generated name of a foreign container ([dbb46c2](https://github.com/us/mocker/commit/dbb46c27e1a4400c69bc97d1a210ead49dd9250c))
* **run:** stop looking for a free name after 20 tries ([a4a0a7e](https://github.com/us/mocker/commit/a4a0a7e197a6daffa70e5572095e5ba59ed045e9))
* say which accepted options have no effect ([280168b](https://github.com/us/mocker/commit/280168b68aa32382dbeedc61a8634f376174a6e2))
* **serve:** leave a socket alone that another process listens on ([9c517b3](https://github.com/us/mocker/commit/9c517b3f99f9492a5a65601fa03b1916c9816534))
* stop passing Apple's container CLI flags and verbs it lacks ([3ca0c55](https://github.com/us/mocker/commit/3ca0c5501db10618e713f6395f92887556a1f7e8))
* **volume:** refuse to remove a volume that a container mounts ([0b6c332](https://github.com/us/mocker/commit/0b6c332eca7bb6e6731d9053f7c98c4e9564c93f))
* **wait:** stop printing an exit code the runtime does not give ([f5056d6](https://github.com/us/mocker/commit/f5056d6d30884f22379ecaa722d2b05e52dc854e))


### Performance Improvements

* **stop:** stop several containers at once ([f11781c](https://github.com/us/mocker/commit/f11781c6bc112305c02e8f5728fb8ff8d573f69e))

## [0.9.10](https://github.com/us/mocker/compare/v0.9.9...v0.9.10) (2026-10-28)


### Features

* **context:** add mocker context ls|show|use|inspect ([2a22e55](https://github.com/us/mocker/commit/2a22e55d4c2eed87e904ff90efd220b07977f56d))

## [0.9.9](https://github.com/us/mocker/compare/v0.9.8...v0.9.9) (2026-10-25)


### Bug Fixes

* **compose:** use a local image given by ID instead of pulling it ([5f7cf44](https://github.com/us/mocker/commit/5f7cf445b8419d9a47f46defa97119deac849da0))
* **compose:** use a local image ID with a platform, never fail a pull ([8e51216](https://github.com/us/mocker/commit/8e512166bda1a9bcf4fb36de03efdd7efe032f0e))
* **ps:** honor name candidate order and ID case in ancestor= ([8187c62](https://github.com/us/mocker/commit/8187c625f8db3ca9aa974eef1cda8607720b1f11))
* **ps:** match `--filter ancestor=` by image, not by the text that started the container ([5c9c678](https://github.com/us/mocker/commit/5c9c678f6f4997ce488347fbd2e8664c60931098))
* **ps:** resolve ancestor= by name first, then by ID, like rmi and run ([726e110](https://github.com/us/mocker/commit/726e110ae1b865153e65feb99b77da77539c9da4))
* **rmi:** refuse an ID shared by several tags unless forced, as Docker does ([ac8e1a7](https://github.com/us/mocker/commit/ac8e1a7040725b655c963137e884ca16add3f796))
* **run:** accept an image ID where an image name goes, as Docker does ([e242131](https://github.com/us/mocker/commit/e24213118075e1eb68c3823c7686afbd160f9836))

## [0.9.8](https://github.com/us/mocker/compare/v0.9.7...v0.9.8) (2026-10-25)


### Bug Fixes

* **compose:** build a service with `platform:` for that platform ([cc12e2c](https://github.com/us/mocker/commit/cc12e2c52a818692b8459727c1a1045d35227752))
* **compose:** honor the service `platform:` key ([543385f](https://github.com/us/mocker/commit/543385fce111676d0777dc7e6a61ed4a99e62af2))
* **cp:** copy through `container cp` so directories and binary files work ([65ed689](https://github.com/us/mocker/commit/65ed689fee20650868bffe7e3e5b93ff1381afca))
* **cp:** refuse service-to-service compose cp, never fail with no message ([557b2ce](https://github.com/us/mocker/commit/557b2cedb1158487e4aaf33628a2da119f2793e2))
* **cp:** validate compose cp arguments before a dry run ([b94d9d3](https://github.com/us/mocker/commit/b94d9d3e410cb05adde698df9c2a649d91875bb4))
* **exec:** forward -e/-w/-u/-d/--env-file and return the command's exit code ([817edbe](https://github.com/us/mocker/commit/817edbea581a8aee04047279aaee1d6da661b33f))
* **exec:** let SIGTERM stop mocker while an exec waits ([c14f8d0](https://github.com/us/mocker/commit/c14f8d09cc2c8b53031c52ed7785fdf61463234d))
* **exec:** spawn in the terminal's process group so -it reads the tty ([af733cf](https://github.com/us/mocker/commit/af733cf0ac2fe873300adf1f8d7e1cfd646f2763))
* **images:** make the dangling filter select what image prune removes ([77e4cfb](https://github.com/us/mocker/commit/77e4cfb451f843209f801222c5c5d885c55a8171))
* **images:** print 12 hex digits for short image IDs, matching Docker ([a19eb1b](https://github.com/us/mocker/commit/a19eb1b1a54cfcf5d84155b2bd6872c717c003ab))
* **ls:** reject unknown --filter keys instead of returning the unfiltered list ([ee86582](https://github.com/us/mocker/commit/ee86582ee280ad260d10bc7c1e6cb29c08d271ce))
* **prune:** keep every image an existing container still uses ([b28a22e](https://github.com/us/mocker/commit/b28a22e42c552bd55fc89f973149c629ac1115e6))
* **prune:** make system/image prune do what they promise, add builder prune ([3e80fa8](https://github.com/us/mocker/commit/3e80fa896292463349c5be2ec6af8905c9170e56))
* **prune:** read an empty runtime container listing as no containers ([27db84e](https://github.com/us/mocker/commit/27db84e96337eaf6f7b1800bb158e856f3456204))

## [0.9.7](https://github.com/us/mocker/compare/v0.9.6...v0.9.7) (2026-10-20)


### Features

* **completion:** add mocker completion bash|zsh|fish ([3fa3457](https://github.com/us/mocker/commit/3fa34570608606465311849b4da7fde63d33b64f))
* **info:** add top-level info command with --format support ([2c550c8](https://github.com/us/mocker/commit/2c550c80ad21f2430cc138c7455a9186031bb4ef))


### Bug Fixes

* **run:** clean up failed attached runs, forward signals, fix compose run ([99b0c0f](https://github.com/us/mocker/commit/99b0c0f11b2905d13d0dd620c82a3d8a6dcc7c3d))
* **run:** refuse a name the runtime already holds ([9f3b76a](https://github.com/us/mocker/commit/9f3b76a58bcd059a85ccde8ad326f98e81d6de18))
* **run:** run attached containers in the foreground and return their exit code ([50c7bf6](https://github.com/us/mocker/commit/50c7bf6db48be0a3ee5d2656205a067df115ad1d))

## [0.9.6](https://github.com/us/mocker/compare/v0.9.5...v0.9.6) (2026-10-19)


### Bug Fixes

* **build:** make --tag optional and repeatable, matching Docker ([a1c1559](https://github.com/us/mocker/commit/a1c15591ce76830c88ac04508e58dc55858d925c))

## [0.9.5](https://github.com/us/mocker/compare/v0.9.4...v0.9.5) (2026-10-19)


### Features

* **compose:** join every network a service lists ([1e69b39](https://github.com/us/mocker/commit/1e69b39f86b148db0d8d441854fb07000ad9f62a))

## [0.9.4](https://github.com/us/mocker/compare/v0.9.3...v0.9.4) (2026-09-30)


### Features

* **volume:** back named volumes with native container volumes ([5b67989](https://github.com/us/mocker/commit/5b679894abc5a533f6b1e379cd67ac946e4440a6))


### Bug Fixes

* **container:** act on the runtime's container state, not a stale record ([c6d2565](https://github.com/us/mocker/commit/c6d2565a86fb20662e1dea25aa0b72097c63d834))
* **inspect:** report the applied memory limit in HostConfig ([cf68e47](https://github.com/us/mocker/commit/cf68e47c61f993d15b9eefc8a2cd273272d57b3c))

## [0.9.3](https://github.com/us/mocker/compare/v0.9.2...v0.9.3) (2026-08-24)


### Bug Fixes

* **cli:** keep --entrypoint a single token, matching Docker ([c950d9f](https://github.com/us/mocker/commit/c950d9f41712b5a5a7ee8d58db294489f5d75fe3))
* **compose:** support the entrypoint field in service definitions ([3f50557](https://github.com/us/mocker/commit/3f5055717721df50ba99242262aea57aa30dbe16))

## [0.9.2](https://github.com/us/mocker/compare/v0.9.1...v0.9.2) (2026-08-18)


### Bug Fixes

* **compose:** fail fast on unusable and missing external volumes ([2d3a32a](https://github.com/us/mocker/commit/2d3a32a31346311978549505667b8add7f59e1f8))
* **compose:** mount named volumes so data survives --force-recreate ([5d6f5af](https://github.com/us/mocker/commit/5d6f5af0c1dcf20142557fd2a024c8f0adad48ab))

## [0.9.1](https://github.com/us/mocker/compare/v0.9.0...v0.9.1) (2026-08-09)


### Features

* **image:** remove images by ID or digest prefix ([7ed8504](https://github.com/us/mocker/commit/7ed85045a2c19f9c114450ba58d29b65f387ceef))


### Bug Fixes

* **compose:** expose the resolved project name to interpolation ([4e9ecf3](https://github.com/us/mocker/commit/4e9ecf385439a62c82cbb4b51cdc1f34515cda51))

## [0.9.0](https://github.com/us/mocker/compare/v0.8.0...v0.9.0) (2026-08-09)


### ⚠ BREAKING CHANGES

* **compose:** containers now really join the networks a compose file declares, so services that relied on every container sharing the runtime's global network can no longer reach services in other projects. Networks are no longer stored under ~/.mocker/networks; `network connect`/`disconnect` report that the runtime does not support them. MockerKit: NetworkInfo.created is optional, NetworkManager's methods are async and throwing, and ObservedContainer gained a network field.

### Features

* **compose:** make networks real, add external:, down --rmi and honored flags ([b868cc5](https://github.com/us/mocker/commit/b868cc5f2b5082c507bf12a1f2a126350b847655))


### Bug Fixes

* **compose:** keep rm working with -v, and keep the runtime's network error ([2859bcd](https://github.com/us/mocker/commit/2859bcddee5843e78540d4ab6289d0d5ba931448))
* **runtime:** stop shelling out from deadlocking multi-call commands ([1cddcbe](https://github.com/us/mocker/commit/1cddcbe4d886a185576471f5de0478d2b68b0e4d))

## [0.8.0](https://github.com/us/mocker/compare/v0.7.2...v0.8.0) (2026-08-09)


### ⚠ BREAKING CHANGES

* **compose:** projects that set COMPOSE_PROJECT_NAME or a top-level name: resolve to that name now, and names are normalized to [a-z0-9_-], so existing containers, volumes and networks created under the previous name are no longer matched. compose build tags <project>-<service>:latest instead of the bare service name. MockerKit: ImageInfo.size and ImageInfo.created are optional, and ComposeEvent has a new volumeRemoved case.

### Features

* **compose:** support include:, honor project name, volumes and dry-run ([8b6705a](https://github.com/us/mocker/commit/8b6705ad6aa42b9fc047e60fb66177ff7753fc19))

## [0.7.2](https://github.com/us/mocker/compare/v0.7.1...v0.7.2) (2026-07-06)


### Bug Fixes

* **compose:** accept --project-directory pre-subcommand ([4ea618d](https://github.com/us/mocker/commit/4ea618d3bd7d80ed64deab547a1b2e7420f4ce68))

## [0.7.1](https://github.com/us/mocker/compare/v0.7.0...v0.7.1) (2026-07-04)


### Features

* **compose:** accept --file long flag for Docker parity ([051ff97](https://github.com/us/mocker/commit/051ff970a8cfc835565418c7fd8aee9f78d1894c))
* **compose:** read stdin content from -f - ([ea462d5](https://github.com/us/mocker/commit/ea462d55a7fbedc6b613478ec5a8f8f793850597))


### Bug Fixes

* **compose:** anchor bind-mount sources to --project-directory ([9df29ad](https://github.com/us/mocker/commit/9df29adf68df3b16b7be0484dd72511bc1b21a58))
* **compose:** reconcile up -d by service config hash ([25fc6df](https://github.com/us/mocker/commit/25fc6df58b1e5fc2d4f141d542ac1f1cb09873a8))
* **compose:** start stopped containers on up -d reconcile ([382190a](https://github.com/us/mocker/commit/382190afe59e392f9321bd630c4815d75354484c))
* **runtime:** honor --memory and compose mem_limit ([cc57399](https://github.com/us/mocker/commit/cc573990560f1770aace4d03b18ab35df147ec51)), closes [#62](https://github.com/us/mocker/issues/62)

## [0.7.0](https://github.com/us/mocker/compare/v0.6.1...v0.7.0) (2026-07-03)


### ⚠ BREAKING CHANGES

* **compose:** 'ComposeFile.load(...)' now requires a 'projectDir: URL' parameter. '.env' discovery and the default compose project name anchor to the resolved project directory (explicit '--project-directory', else the first '-f' file's directory, else the current working directory) instead of each compose file's own directory.

### Features

* **registry:** support keychain-backed registry authentication ([50e9e74](https://github.com/us/mocker/commit/50e9e74da93cde55d4ad1b9abdd4efbedf69c84a)), closes [#53](https://github.com/us/mocker/issues/53)


### Bug Fixes

* **compose:** honor Docker's project-directory anchoring model ([#54](https://github.com/us/mocker/issues/54)) ([eb422bb](https://github.com/us/mocker/commit/eb422bb7b5fe5b28508db6ad8c7a6f2845125c30))
* **publish:** honor [host-ip:] prefix in -p and compose ports ([c26af4d](https://github.com/us/mocker/commit/c26af4d0b9235b290e2bdc0a6bd9fa13cd6168b9)), closes [#55](https://github.com/us/mocker/issues/55)

## [0.6.1](https://github.com/us/mocker/compare/v0.6.0...v0.6.1) (2026-07-01)


### Bug Fixes

* **compose:** resolve relative volume paths to absolute before mounting ([ea4e7d1](https://github.com/us/mocker/commit/ea4e7d1d9796af6ce9313864bca1c08acc006a93))

## [0.6.0](https://github.com/us/mocker/compare/v0.5.4...v0.6.0) (2026-06-30)


### ⚠ BREAKING CHANGES

* 'mocker network inspect' now returns a Docker-compatible JSON array with the moby v29.6.1 network.Inspect shape (PascalCase keys, nested IPAM, Containers map) instead of the previous lowercase NetworkInfo object. Scripts consuming '.subnet' / '.gateway' / '.containers' (string array) must migrate to '.IPAM.Config[0].Subnet' / '.IPAM.Config[0].Gateway' / '.Containers' (map). Multi-arg invocation now returns one combined array (previously single-arg only).

### Bug Fixes

* make network inspect Docker-compatible ([#48](https://github.com/us/mocker/issues/48)) ([57f53c1](https://github.com/us/mocker/commit/57f53c18a20139b618b2e2c8be0fe9eecba7ef17))

## [0.5.4](https://github.com/us/mocker/compare/v0.5.3...v0.5.4) (2026-06-28)


### Features

* **serve:** Docker Engine API daemon foundation (mocker serve) ([b110ad2](https://github.com/us/mocker/commit/b110ad2d2cc3c66deb21667ad38e6ed6d07d0400))
* **serve:** engine-backed read endpoints (docker ps, images, info, inspect) ([62179e4](https://github.com/us/mocker/commit/62179e45e04f51b5066ba67cf76de12632032ce7))


### Bug Fixes

* **engine:** drain runCLI output concurrently to avoid large-output deadlock ([2694c42](https://github.com/us/mocker/commit/2694c42a453599b319b707599f01e9666ff0111e))

## [0.5.3](https://github.com/us/mocker/compare/v0.5.2...v0.5.3) (2026-06-27)


### Features

* **inspect:** evaluate -f/--format as a Go-template across all inspect commands ([df10b86](https://github.com/us/mocker/commit/df10b865ffc43d3fafad607296bb79a76085901d))


### Bug Fixes

* decode Apple inspect state object and nested ipv4 address ([ee030ae](https://github.com/us/mocker/commit/ee030ae41d2c17155fa24d146dfb438af8c7f435))
* drop fake exit code from stopped container display ([c64fd47](https://github.com/us/mocker/commit/c64fd471b4b0682b909c4444dca70c22d80a4c0b))
* **inspect:** surface unsupported-template error via LocalizedError ([804b370](https://github.com/us/mocker/commit/804b3701571f08d72ce80d41ffa3ee4c52b08c66))

## [0.5.2](https://github.com/us/mocker/compare/v0.5.1...v0.5.2) (2026-06-26)


### Features

* **inspect:** Docker-compatible container inspect output ([b064631](https://github.com/us/mocker/commit/b0646311d40ba0324da71023af223bea6a7e76fe)), closes [#36](https://github.com/us/mocker/issues/36)

## [0.5.1](https://github.com/us/mocker/compare/v0.5.0...v0.5.1) (2026-06-26)


### Features

* **compose:** parse deploy.restart_policy and wire restartPolicy through orchestrator ([656a845](https://github.com/us/mocker/commit/656a845013de06ed4637a2c23b750363b7f8eca6))
* **compose:** parse resource limits (mem_limit, cpus, deploy.resources) and forward to container runtime ([1918762](https://github.com/us/mocker/commit/191876203205fb2b2ed6f7b823837beff12b51a1))


### Bug Fixes

* **compose:** sanitize fractional cpu counts for Apple container CLI ([781a04a](https://github.com/us/mocker/commit/781a04a9303865abc53b69fe6cdd3d388c21db9c))

## [0.5.0](https://github.com/us/mocker/compare/v0.4.1...v0.5.0) (2026-06-22)


### ⚠ BREAKING CHANGES

* subcommand flags placed AFTER the image/container/service are now captured as container command arguments. 'mocker exec ctn -it bash' must become 'mocker exec -it ctn bash'.

### Features

* **compose:** add --quiet, --services, and service args to compose ps ([c351ae7](https://github.com/us/mocker/commit/c351ae7365ac12ff14454f26c193fd444222f01a)), closes [#32](https://github.com/us/mocker/issues/32)


### Bug Fixes

* **build:** resolve -f Dockerfile path with Docker parity ([5880740](https://github.com/us/mocker/commit/58807407cb55bac27ba052e499a3b381b611ff02))
* **compose:** resolve build.dockerfile relative to context ([cc4241a](https://github.com/us/mocker/commit/cc4241af6f99aeadf9f7896116bb54a81058c8bb))
* pass container command/args literally in run/create/exec/compose ([c1b6570](https://github.com/us/mocker/commit/c1b65700de4d458af89cb70cf818db4ea34095a7))

## [0.4.1](https://github.com/us/mocker/compare/v0.4.0...v0.4.1) (2026-06-19)


### Features

* **image,container:** add canonical ls group subcommand ([7ff07f1](https://github.com/us/mocker/commit/7ff07f172bb350f9b9b67f76b07c1700e8b55e19))


### Bug Fixes

* make image/container ls flags Docker-accurate ([e1aa122](https://github.com/us/mocker/commit/e1aa1221b210f0b040bb2b53c2d92389164c1a8a))

## [0.4.0](https://github.com/us/mocker/compare/v0.3.2...v0.4.0) (2026-06-16)


### ⚠ BREAKING CHANGES

* image inspect output now uses the Docker ImageInspect shape — a JSON array of objects with PascalCase keys (Id, RepoTags, Created, Size, Config, RootFS, ...) instead of a single object with lowercase keys (id, repository, tag, size, created, labels). The Id field now reports the image config digest (Docker parity) rather than the index digest, so it differs from 'mocker images'. MockerKit consumers: ImageManager.inspect(_:) now returns ImageInspect (was ImageInfo) and takes an optional platform: argument.

### Bug Fixes

* add Docker-compatible ImageInspect model and mapping ([aa318d5](https://github.com/us/mocker/commit/aa318d538cf7b7128ccb8b5cb12487971914c9d9))
* address image inspect review feedback ([8c6c5ec](https://github.com/us/mocker/commit/8c6c5ec3af2df20366b81eeefa84f53b87df7c3c))
* **compose:** forward published ports ([#19](https://github.com/us/mocker/issues/19)) and accept -f before subcommand ([#21](https://github.com/us/mocker/issues/21)) ([#22](https://github.com/us/mocker/issues/22)) ([5255e50](https://github.com/us/mocker/commit/5255e503044246c80d6076f008f2dc4ac6d0e323))
* make image inspect Docker-compatible and honor --type ([2b80af3](https://github.com/us/mocker/commit/2b80af3862298a5f66dfa5332b88f4b62f673772))

## [0.3.2](https://github.com/us/mocker/compare/v0.3.1...v0.3.2) (2026-06-11)


### Features

* **build:** forward --builder to container build ([3024963](https://github.com/us/mocker/commit/3024963403b127c5193c00c4cb3dc422e0c2ce96)), closes [#10](https://github.com/us/mocker/issues/10)


### Bug Fixes

* **compose:** forward build.target/args and honor image+build ([#14](https://github.com/us/mocker/issues/14)) ([31a9a69](https://github.com/us/mocker/commit/31a9a6987590c5ba2d7a7931a24a18e072a1e4b2))

## [0.3.1](https://github.com/us/mocker/compare/v0.3.0...v0.3.1) (2026-05-05)


### Bug Fixes

* **manifest:** orphan blob safety, CLI UX, and version sync ([a27f94d](https://github.com/us/mocker/commit/a27f94da31745a732396ad11d4450862056b9702))

## [0.3.0](https://github.com/us/mocker/compare/v0.2.1...v0.3.0) (2026-05-05)


### ⚠ BREAKING CHANGES

* **build:** MockerKit consumers calling `ImageManager.build(platform:)` must migrate to `platforms:`.

### Features

* **build:** support multi-platform builds via repeated --platform ([685979b](https://github.com/us/mocker/commit/685979bc442561b424b18e56a887df86dc181d44))
* **config:** auto-detect Apple container CLI store ([941ea6b](https://github.com/us/mocker/commit/941ea6bf4a839cce84f0e0ee4a3669422c95314a))
* **manifest:** add 'manifest add', 'rm', and 'push' subcommands ([b6fa46a](https://github.com/us/mocker/commit/b6fa46a3b3e1fa418f7727cc6ee66000fb197866))
* **manifest:** add 'mocker manifest annotate' for platform metadata overrides ([3d7f7a9](https://github.com/us/mocker/commit/3d7f7a93c63177effcc3b9f6fb080d7a6030eab5))
* **manifest:** add 'mocker manifest create' to assemble OCI image indexes ([a62312d](https://github.com/us/mocker/commit/a62312dd981eed62ebb5555443d854f52f13e129))
* **manifest:** add 'mocker manifest inspect' for OCI image indexes ([d051edb](https://github.com/us/mocker/commit/d051edb2c3c1370de0b30b71d28ded84869689c5))


### Bug Fixes

* **image:** wire --platform through pull/push and drop hardcoded arm64 ([148d045](https://github.com/us/mocker/commit/148d0453f4d271c88dbd46c7fd9de4cee29952d6))

## [0.2.1](https://github.com/us/mocker/compare/v0.2.0...v0.2.1) (2026-04-25)


### Features

* add nested virtualization support for run/create ([85362fa](https://github.com/us/mocker/commit/85362fa5599707550a671d07f40a24fe0b1c30a5)), closes [#4](https://github.com/us/mocker/issues/4)

## [0.2.0] - 2026-03-28

### Added
- Forward Apple CLI flags in `mocker run`: `-i`, `-t`, `-c`, `-m`, `--label`, `--cidfile`, `--rm`, `--tmpfs`, `--dns-search`, `--dns-option`, `--platform`
- Forward Apple CLI flags in `mocker build`: `--label`, `--quiet`, `--progress`, `--output`
- `ProcessRunner` protocol and `MockProcessRunner` actor for testability
- 16 new tests (42 total, was 26): `ContainerEngine`, `ComposeOrchestrator`, and flag enforcement coverage

### Changed
- **BREAKING:** `mocker create`, `rename`, `pause`, `unpause` now return explicit unsupported errors instead of silently mutating local metadata
- **BREAKING:** `mocker login` / `logout` now return unsupported error (credentials were never consumed by pull/push)
- Unsupported flags in `mocker run` now produce stderr warnings
- Hostname parser now uses the assigned name instead of the inspect hostname field
- All version strings unified via `Version.currentVersion`
- Volume list prunes stale entries where `_data/` directory no longer exists
- Feature claims qualified across READMEs ("Docker CLI compatible" not "full compatibility")
- 12 commands marked `[unsupported]` in COMMANDS.md

### Security
- Fix shell injection in `copyToContainer` — replaced `sh -c` with stdin pipe to `tee`
- Fix shell injection in compose hostname injection — same pattern
- Fix pipe-buffer deadlock in both paths (async `terminationHandler` instead of blocking `waitUntilExit`)

## [0.1.9] - 2026-03-14

### Added
- **Full Docker CLI flag compatibility** across all 111 commands/subcommands
- `mocker commit` command with `--author`, `--change`, `--message`, `--no-pause`
- `mocker container prune` command with `--filter`, `--force`
- `mocker container export` (moved under `container` subcommand group)
- `mocker image rm` command with `--force`, `--no-prune`, `--platform`
- `mocker image inspect` command with `--format`, `--platform` and JSON output
- `mocker image prune` command with `--all`, `--filter`, `--force`
- `mocker run` / `mocker create`: added ~50 Docker-compatible flags including `--attach`, `--cpu-shares`, `--publish-all`, `--quiet`, `--sig-proxy`, `--oom-kill-disable`, `--annotation`, `--blkio-weight`, `--cap-add/drop`, `--cgroup-parent`, `--cgroupns`, `--cidfile`, `--cpus`, `--device`, `--dns`, `--entrypoint`, `--gpus`, `--health-cmd`, `--init`, `--ipc`, `--link`, `--log-driver`, `--mac-address`, `--memory`, `--network-alias`, `--pid`, `--platform`, `--privileged`, `--read-only`, `--restart`, `--runtime`, `--security-opt`, `--shm-size`, `--stop-signal`, `--stop-timeout`, `--storage-opt`, `--sysctl`, `--tmpfs`, `--ulimit`, `--userns`, `--volumes-from`, `--workdir`
- `mocker build`: added ~25 BuildKit/Buildx flags including `--add-host`, `--allow`, `--annotation`, `--attest`, `--build-context`, `--builder`, `--cache-from`, `--cache-to`, `--call`, `--cgroup-parent`, `--check`, `--iidfile`, `--load`, `--metadata-file`, `--no-cache-filter`, `--output`, `--progress`, `--provenance`, `--push`, `--sbom`, `--secret`, `--shm-size`, `--ssh`, `--ulimit`
- `mocker update`: added `--blkio-weight`, `--cpu-period`, `--cpu-quota`, `--cpu-rt-period`, `--cpu-rt-runtime`, `--cpuset-cpus`, `--cpuset-mems`, `--memory-reservation`, `--memory-swap`
- `mocker history` / `mocker save` / `mocker load` / `mocker import`: added `--platform`
- `mocker images`: added `--tree`
- Network commands: added `--alias`, `--driver-opt`, `--gw-priority`, `--ip`, `--ip6`, `--link`, `--link-local-ip` to `network connect`; added `--attachable`, `--aux-address`, `--config-from`, `--config-only`, `--ingress`, `--internal`, `--ip-range`, `--ipam-driver`, `--ipam-opt`, `--ipv4`, `--ipv6`, `--label`, `--opt`, `--scope` to `network create`; added `--force` to `network disconnect/rm`; added `--format`, `--verbose` to `network inspect`
- Volume commands: added `--label`, `--opt` to `volume create`; added `--format` to `volume inspect`; added `--force` to `volume rm`
- System commands: added `--format` to `system info`; added `--filter` to `system prune`
- Compose: added ~200+ flags across 22 subcommands for full Docker Compose CLI compatibility
- `COMMANDS.md` — comprehensive reference of all 111 supported commands and flags

## [0.1.8] - 2026-03-09

### Added
- `--env-file` flag support for `mocker run` — load environment variables from file

### Fixed
- Homebrew tap commit author and runner configuration (macOS 26)

### CI
- Added PR test workflow with macOS 26 runner

## [0.1.7] - 2026-03-08

### Added
- AGPL-3.0 license
- "Replace docker with mocker" quick-start section in README
- `--rm` flag for `mocker run` — auto-remove container on exit
- MenuBar GUI marked as "coming soon" in docs

### Fixed
- `compose.yaml` and `compose.yml` now recognized as default compose file names (in addition to `docker-compose.yml`)
- Compose variable substitution (`${VAR:-default}`) now resolves correctly
- Named volumes now skip virtiofs bind mount for compatibility
- Container remove stop timeout fixed for faster cleanup

### Changed
- Documentation redesigned with den-style frontmatter and clean formatting

## [0.1.6] - 2026-03-08

### Fixed
- Named volumes now resolve to correct host paths for compose services

## [0.1.5] - 2026-03-08

### Fixed
- Relative build context paths now resolve against CWD correctly

## [0.1.4] - 2026-03-08

### Fixed
- `container build` now always passes `-f` flag to use correct Dockerfile from build context directory

## [0.1.3] - 2026-03-08

### Added
- `compose kill` subcommand
- `--timeout` / `-t` flag for `compose down`

## [0.1.2] - 2026-03-08

### Added
- `compose up` now accepts service names to start specific services
- `compose down` now supports `--remove-orphans` and `--volumes` flags

## [0.1.1] - 2026-03-08

### Added
- Homebrew installation support (`brew tap us/tap && brew install mocker`)
- Release workflow — automated binary builds and homebrew formula updates

### Changed
- Centered header in README

## [0.1.0] - 2026-03-07

### Added
- Initial release of Mocker
- **Container lifecycle**: `run`, `create`, `start`, `stop`, `restart`, `rm`, `kill`, `pause`, `unpause`, `rename`, `wait`, `attach`
- **Container inspection**: `ps`, `inspect`, `logs`, `stats`, `top`, `port`, `diff`, `export`
- **Image management**: `pull`, `push`, `build`, `images`, `tag`, `rmi`, `save`, `load`, `import`, `history`, `search`
- **Network management**: `network create/ls/rm/inspect/connect/disconnect`
- **Volume management**: `volume create/ls/rm/inspect`
- **System**: `system info`, `system prune`, `version`, `events`
- **Docker Compose v2**: `up`, `down`, `ps`, `logs`, `restart`, `build`, `pull`, `push`, `config`, `exec`, `run`, `stop`, `start`, `kill`, `rm`, `pause`, `unpause`, `top`, `events`, `images`, `port`, `cp`
- Real container execution via Apple Containerization framework
- `mocker build` with live streaming output via `container build`
- `mocker stats` — real CPU/memory from VirtualMachine.xpc process
- Port mapping (`-p`) via userspace TCP proxy subprocess
- Inter-service hostname injection for compose networking
- Docker-style short image reference normalization
- JSON state persistence in `~/.mocker/`
- Swift 6 actor-based concurrency throughout

[0.1.9]: https://github.com/us/mocker/compare/v0.1.8...v0.1.9
[0.1.8]: https://github.com/us/mocker/compare/v0.1.7...v0.1.8
[0.1.7]: https://github.com/us/mocker/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/us/mocker/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/us/mocker/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/us/mocker/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/us/mocker/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/us/mocker/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/us/mocker/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/us/mocker/releases/tag/v0.1.0
