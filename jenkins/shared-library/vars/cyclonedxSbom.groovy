// cyclonedxSbom(input: 'image.tar', output: 'sbom-web.cdx.json')
// Writes a CycloneDX SBOM of a saved image into the workspace and archives it.
def call(Map args) {
    String image = args.image ?: 'anchore/syft:v1.57.2'
    sh """
        docker run --rm -v "\$WORKSPACE:/src" ${image} \\
          docker-archive:/src/${args.input} -o cyclonedx-json=/src/${args.output}
    """
    archiveArtifacts artifacts: args.output, fingerprint: true
}
