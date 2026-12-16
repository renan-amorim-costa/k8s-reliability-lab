// The same gates as .github/workflows/security.yml, as a Jenkins pipeline.
// The steps live in a shared library (jenkins/shared-library/vars), loaded by
// Jenkins from this repository; jenkins/ has the controller as code (JCasC).
@Library('lab-lib') _

pipeline {
    agent any
    options {
        timestamps()
        timeout(time: 20, unit: 'MINUTES')
        buildDiscarder(logRotator(numToKeepStr: '20'))
        disableConcurrentBuilds()
    }
    environment {
        REPO = 'ghcr.io/renan-amorim-costa/k8s-reliability-lab-web'
    }
    stages {
        stage('Secrets') {
            steps { gitleaksScan() }
        }
        stage('Manifests') {
            steps { trivyGate(mode: 'config', target: 'apps') }
        }
        stage('Pinned digest') {
            steps { sh 'bash scripts/check-pin.sh' }
        }
        stage('Build') {
            steps {
                script { env.IMAGE = "${env.REPO}:${readFile('image/TAG').trim()}" }
                sh 'docker build -t "$IMAGE" image/'
                sh 'docker save "$IMAGE" -o image.tar'
            }
        }
        stage('Exception guard') {
            steps { sh 'bash scripts/exception-guard.sh "$IMAGE" apps/nginx' }
        }
        stage('Image gate') {
            steps { trivyGate(mode: 'image', target: 'image.tar') }
        }
        stage('SBOM') {
            steps { cyclonedxSbom(input: 'image.tar', output: 'sbom-web.cdx.json') }
        }
    }
    post {
        always { sh 'rm -f image.tar' }
    }
}
