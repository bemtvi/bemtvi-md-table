# bemtvi-md-table

## 1. A table typed without any padding

| Queue | Upstream | Applied by |
|---|---|---|
| ingest | kafka://events | worker-a |
| billing | sqs | cron |

## 2. Column alignment

| Item | Qty | Status |
|:---|---:|:---:|
| apples | 3 | ok |
| a much longer item name | 12000 | backordered |

## 3. Wide characters

| 名前 | Language |
|---|---|
| ラーメン | Japanese |
| pho | Vietnamese |

## 4. Inside a code fence: left as text sdfaoidj foasodfijoaisjd ofiajsodfij aosidj foaisjdofiaj sodifjao isdj foaisj dofija sodifjoasidjf oaijs dofija sodifj oasijdf oaijsd foiaj sdofij aosijdf oajisd ofiajs odfij aosidjf oasijdof ijasodifj oasidjf

The Milky Way or Milky Way Galaxy,[c] or simply the Galaxy,[29] is the galaxy that includes the Solar System, with the name describing the galaxy's appearance from Earth: a hazy band of light seen in the night sky formed by stars in other arms of the galaxy, which are so far away that they cannot be individually distinguished by the naked eye.

```markdown
| a | b |
|---|---|
| left | alone |
```

## 5. A table wider than the window

| Service | Endpoint | Notes | Owner of the universe |
|---|---|---|---|
| ingest | kafka://events.prod.example.com:9092/ingest | Replayed nightly from the cold archive; a backlog over an hour pages the on-call, and the consumer group is shared with the audit pipeline, so pausing it pauses both. | data-platform the quick brown fox jumps over the lazy dog, and a |
| billing | https://billing.internal.example.com/v2/invoices | Batch job at 02:00 UTC. | payments |
| search | grpc://search.internal.example.com:443 | Reindexes on every deploy; expect a few minutes of partial results while the new index warms up behind the alias swap. | discovery |
