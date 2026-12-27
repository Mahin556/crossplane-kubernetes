# crossplane-kubernetes

## Devbox
  - [Devbox Installation](https://www.jetify.com/docs/devbox/installing-devbox/)
  - [Devbox Guide](https://blogs.mahinraza.com/posts/2026-12-23-devbox-guide/)
  - In this tutorial i am using devbox-0.23.2
    ```bash
    devbox shell
    ```

## Floci-aws
  - [Floci-aws Installation](https://floci.io/aws/)
  - [Floci-aws Guide](https://blogs.mahinraza.com/posts/2026-12-17-floci-cli-vs-binary-vs-docker-guide/)
  - I am using a docker image of floci-aws for this tutorial. You can use the binary or docker image as per your convenience.
  - Version used in this tutorial is floci-aws-v0.1.0
  - Environment variable to expose:
      ```
      export AWS_ENDPOINT_URL=http://localhost:4566
      export AWS_ACCESS_KEY_ID=test
      export AWS_SECRET_ACCESS_KEY=test
      export AWS_DEFAULT_REGION=us-east-1
      ```
  - Access:
      ```bash
      docker compose -f floci-compose.yaml up -d

      http://localhost:4566 - AWS endpoint url
      http://localhost:4500 - Floci-aws dashboard
      ```

## Act
```bash
export DOCKER_HOST="$(docker context inspect "$(docker context show)" \
  --format '{{ .Endpoints.docker.Host }}')"
```
