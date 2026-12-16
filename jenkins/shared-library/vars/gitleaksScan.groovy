// gitleaksScan() - scans the whole git history of the workspace for secrets.
// Runs the tool as a container, so the Jenkins agent only needs the docker CLI.
def call(Map args = [:]) {
    String image = args.image ?: 'ghcr.io/gitleaks/gitleaks:v8.30.1'
    // the checkout belongs to the jenkins user and the container runs as root:
    // git refuses a repository owned by someone else unless it is marked safe
    sh """
        docker run --rm \\
          -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \\
          -v "\$WORKSPACE:/repo" ${image} git /repo --redact --verbose
    """
}
