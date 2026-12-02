import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import { openDemoDatabase } from './showcase-db.ts'

process.env.GAME_JAM_DEMO_DB = 'memory://'

type Database = Awaited<ReturnType<typeof openDemoDatabase>>

function asGuest<T>(db: Database, statement: string, args: unknown[] = []) {
  return db.transaction(async tx => {
    await tx.exec('set local role anon')
    const { rows } = await tx.query<{ value: T }>(statement, args)
    return rows[0].value
  })
}

function getShowcase(db: Database) {
  return asGuest<{
    phase: string
    gallery_open: boolean
    projects: { id: string; authors: string; screenshots: string[] }[]
    results: { project_id: string; player_votes: number; developer_votes: number }[] | null
  }>(db, 'select public.get_game_jam_showcase() as value')
}

test('gallery opening, guest vote cutoff, repeat delivery and private tallies', async () => {
  const db = await openDemoDatabase()
  try {
    const vote = (project: string, kind: string, ballot = randomUUID()) =>
      asGuest<string>(db, 'select public.cast_game_jam_vote($1, $2, $3) as value', [project, kind, ballot])
    const initial = await getShowcase(db)
    const [first, second] = initial.projects
    const ballot = randomUUID()

    await db.exec("update game_jam_showcase.settings set gallery_opens_at = now() + interval '1 hour', opens_at = now() + interval '1 day'")
    const scheduled = await getShowcase(db)
    assert.equal(scheduled.gallery_open, false)
    assert.deepEqual(scheduled.projects, [])
    assert.equal(scheduled.phase, 'scheduled')
    assert.equal(scheduled.results, null)
    assert.equal(await vote(first.id, 'player'), 'scheduled')

    await db.exec("update game_jam_showcase.settings set gallery_opens_at = now() - interval '1 hour'")
    assert.equal((await getShowcase(db)).gallery_open, true)
    assert.equal(await vote(first.id, 'player'), 'scheduled')
    await db.exec("update game_jam_showcase.settings set opens_at = now() - interval '1 minute'")
    assert.equal(await vote(randomUUID(), 'player'), 'unavailable')
    await assert.rejects(vote(first.id, 'other'), { code: '22023' })
    const attempts = await Promise.all([vote(first.id, 'player', ballot), vote(first.id, 'player', ballot)])
    assert.deepEqual(attempts.sort(), ['already_recorded', 'recorded'])
    assert.equal(await vote(first.id, 'developer', ballot), 'unavailable')
    assert.equal(await vote(first.id, 'developer'), 'recorded')
    assert.equal(await vote(second.id, 'developer'), 'recorded')
    assert.equal((await getShowcase(db)).phase, 'open')
    assert.equal((await getShowcase(db)).results, null)
    await assert.rejects(asGuest(db, 'select count(*) as value from game_jam_showcase.votes'), { code: '42501' })

    await db.exec("update game_jam_showcase.settings set closes_at = now() - interval '1 second'")
    assert.equal(await vote(second.id, 'player'), 'closed')
    assert.equal(await vote(first.id, 'player', ballot), 'already_recorded')
    const final = await getShowcase(db)
    assert.equal(final.phase, 'closed')
    assert.deepEqual(final.results, [
      { project_id: first.id, player_votes: 1, developer_votes: 1 },
      { project_id: second.id, player_votes: 0, developer_votes: 1 },
    ])
  } finally {
    await db.close()
  }
})

test('only the team leader can submit and read their entry before the gallery opens', async () => {
  const db = await openDemoDatabase()
  try {
    const team = randomUUID()
    const leader = randomUUID()
    const other = randomUUID()
    await db.query('insert into public.teams values ($1, $2, $3)', [team, '测试队', leader])
    await db.exec('update game_jam_showcase.settings set opens_at = null, closes_at = null, gallery_opens_at = null')

    function asMember<T>(user: string, statement: string, args: unknown[] = []) {
      return db.transaction(async tx => {
        await tx.exec('set local role authenticated')
        await tx.query("select set_config('request.jwt.claim.sub', $1, true)", [user])
        const { rows } = await tx.query<{ value: T }>(statement, args)
        return rows[0].value
      })
    }
    const images = ['https://example.com/first.png', 'https://example.com/second.png']
    const save = (user: string, title: string, screenshots = images) =>
      asMember<string>(user, 'select public.save_game_jam_work($1, $2, $3, $4, $5, $6, $7) as value',
        [team, title, '游戏介绍', '王五、赵六', 'https://example.com/download', null, screenshots])
    const get = (user: string) =>
      asMember<{ id: string; authors: string; title: string; screenshots: string[]; cover_url: string | null } | null>(
        user, 'select public.get_my_game_jam_work($1) as value', [team])

    await assert.rejects(save(other, '测试游戏'), { code: '42501' })
    await assert.rejects(save(leader, '测试游戏', ['file:///screenshot.png']), { code: '22023' })
    const id = await save(leader, '测试游戏')
    assert.equal(await save(leader, '更新游戏标题'), id)
    assert.equal(await get(other), null)
    assert.deepEqual(await get(leader), {
      id, authors: '王五、赵六', title: '更新游戏标题', screenshots: images, cover_url: null,
      team_name: '测试队', description: '游戏介绍', download_url: 'https://example.com/download',
    })
    await assert.rejects(asGuest(db, 'select public.get_my_game_jam_work($1) as value', [team]), { code: '42501' })
    assert.deepEqual((await getShowcase(db)).projects, [])
    await db.exec("update game_jam_showcase.settings set submissions_close_at = now() - interval '2 minutes', gallery_opens_at = now() - interval '1 minute'")
    await assert.rejects(save(leader, '截止后编辑'), { code: '22023', detail: 'submissions_closed' })
    assert.equal((await getShowcase(db)).projects.find(project => project.id === id)?.authors, '王五、赵六')
  } finally {
    await db.close()
  }
})

test('work image uploads are restricted to the captain, team folder and submission window', async () => {
  const db = await openDemoDatabase()
  try {
    await db.exec(`
      create schema storage;
      create table storage.buckets (id text, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
      create table storage.objects (bucket_id text, name text);
      alter table storage.objects enable row level security;
      grant usage on schema storage to anon, authenticated;
      grant insert on storage.objects to anon, authenticated;
    `)
    await db.exec(await readFile(new URL('../supabase/migrations/20261202_work_images.sql', import.meta.url), 'utf8'))
    const captain = randomUUID()
    const team = randomUUID()
    const image = `${team}/${randomUUID()}.png`
    await db.query('insert into public.teams values ($1, $2, $3)', [team, '测试队', captain])

    function upload(user: string | null, name = image, bucket = 'game-jam-work-images') {
      return db.transaction(async tx => {
        await tx.exec(user ? 'set local role authenticated' : 'set local role anon')
        if (user) await tx.query("select set_config('request.jwt.claim.sub', $1, true)", [user])
        await tx.query('insert into storage.objects values ($1, $2)', [bucket, name])
      })
    }
    await upload(captain)
    await assert.rejects(upload(null), { code: '42501' })
    await assert.rejects(upload(randomUUID()), { code: '42501' })
    await assert.rejects(upload(captain, `${randomUUID()}/${randomUUID()}.png`), { code: '42501' })
    await assert.rejects(upload(captain, `${team}/${randomUUID()}.svg`), { code: '42501' })
    await assert.rejects(upload(captain, image, 'other-bucket'), { code: '42501' })
    await db.exec("update game_jam_showcase.settings set opens_at = null, closes_at = null, gallery_opens_at = null, submissions_close_at = now() - interval '1 second'")
    await assert.rejects(upload(captain), { code: '42501' })
  } finally {
    await db.close()
  }
})
