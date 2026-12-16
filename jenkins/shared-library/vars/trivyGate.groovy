// trivyGate(mode: 'config', target: 'apps')       - manifest misconfiguration
// trivyGate(mode: 'image',  target: 'image.tar')  - a saved image (docker save)
// Fails the build on HIGH or CRITICAL. In image mode it applies .trivyignore,
// where every accepted risk carries a reason and an expiry date (scenario 007).
def call(Map args) {
    String mode = args.mode
    String target = args.target
    String severity = args.severity ?: 'HIGH,CRITICAL'
    String image = args.image ?: 'aquasec/trivy:0.77.0'
    if (!(mode in ['config', 'image'])) {
        error "trivyGate: mode must be 'config' or 'image', got '${mode}'"
    }
    String what = mode == 'image'
        ? "--ignore-unfixed --ignorefile /src/.trivyignore --input /src/${target}"
        : "/src/${target}"
    // the vulnerability database is cached in a named volume between builds
    sh """
        docker run --rm -v "\$WORKSPACE:/src" -v trivy-cache:/root/.cache/ \\
          ${image} ${mode} --severity ${severity} --exit-code 1 ${what}
    """
}
