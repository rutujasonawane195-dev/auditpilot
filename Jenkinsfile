pipeline {
  agent any
  environment {
    AWS_ACCESS_KEY_ID     = credentials('aws-key-id')
    AWS_SECRET_ACCESS_KEY = credentials('aws-secret')
    AWS_DEFAULT_REGION    = 'ap-south-1'
    AWS_REGION            = 'ap-south-1'
    REPO                  = 'auditpilot'
  }
  stages {
    stage('Checkout') {
      steps {
        sh 'git log -1 --oneline'
      }
    }
    stage('Configure AWS & Registry') {
      steps {
        script {
          env.ACCOUNT_ID = sh(returnStdout: true, script: 'aws sts get-caller-identity --query Account --output text').trim()
          env.REGISTRY   = "${env.ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
          env.IMAGE      = "${env.REGISTRY}/${REPO}"
          echo "Building for Account: ${env.ACCOUNT_ID} in ${AWS_REGION}"
        }
      }
    }
    stage('Build image') {
      steps {
        sh 'docker build -t $IMAGE:$BUILD_NUMBER -t $IMAGE:latest .'
      }
    }
    stage('Run tests') {
      steps {
        sh 'docker run --rm $IMAGE:$BUILD_NUMBER pytest -q'
      }
    }
    stage('Push to ECR') {
      steps {
        sh '''
          aws ecr get-login-password --region $AWS_REGION | \
            docker login --username AWS --password-stdin $REGISTRY
          docker push $IMAGE:$BUILD_NUMBER
          docker push $IMAGE:latest
        '''
      }
    }
    stage('Deploy') {
      steps {
        sh 'bash scripts/deploy_remote.sh'
      }
    }
  }
  post {
    always {
      sh 'docker image prune -f || true'
    }
  }
}
