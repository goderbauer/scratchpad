# Dart on Google Cloud Experiments

Cloud Drop is a small asynchronous text-processing service running on Cloud Run:
callers submit raw text to `POST /notes` using an `X-Api-Token` validated
against a secret loaded from Secret Manager, which stores the text file in
Cloud Storage. The call creates a pending metadata record in Firestore,
queues the note ID on Pub/Sub, and returns the ID immediately. In the
background, a worker picks up the Pub/Sub message, downloads the text from
Cloud Storage, computes basic stats like word and line counts, and updates the
Firestore record to `done` so callers can retrieve the status and results via 
`GET /notes/<id>`. Additionally, callers can call `GET /ping` for health
checks.

## Deployment

Server:
```shell
gcloud run deploy notes-service \
 --source . \
 --region=us-central1 \
 --no-allow-unauthenticated \
 --ingress=internal
```

Worker:
```shell
gcloud run worker-pools deploy notes-worker \
 --source . \
 --region=us-central1 \
 --command=/app/worker/bin/worker
```