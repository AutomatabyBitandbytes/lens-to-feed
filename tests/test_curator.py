import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from analyzer import curator as c


def fake_native(first,*args,**kwargs):
    if first=='distances':
        return [[.05]*n for n in range(len(kwargs['paths']))]
    if first=='geo':
        return {}
    if first.read_bytes()==b'bad':
        raise ValueError('bad photo')
    for file in args:
        file.touch()
    return dict(feature=True,raw_score=-.8,is_utility=True,gps=[1,2])


class Pipeline(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.project = self.root/'output'
        self.project.mkdir()
        for name,value in [('a.HEIF',b'x'),('b.jpeg',b'x'),('c.heic',b'y'),('bad.jpg',b'bad')]:
            (self.root/name).write_bytes(value)

    @patch('analyzer.curator.native',side_effect=fake_native)
    @patch('analyzer.curator.time.sleep')
    def test_progress(self,*_):
        args = ['photo-curator','--input',str(self.root),
                '--project',str(self.project),'--no-llm']
        with patch('sys.argv',args), patch('sys.stderr',new_callable=io.StringIO) as err:
            c.main()
            self.assertEqual(err.getvalue(),'')
        review = self.project/'review.html'
        self.assertFalse(review.exists())
        review.write_text('old snapshot')
        (self.root/'added.png').write_bytes(b'added')
        args = ['photo-curator','--input',str(self.root),'--project',str(self.project),'--no-llm','--progress']
        with patch('sys.argv',args), patch('sys.stderr',new_callable=io.StringIO) as err:
            self.assertEqual(c.main()['images'],4)
            self.assertEqual(review.read_text(),'old snapshot')
            self.assertNotIn('review.html',err.getvalue())
            for msg in ('Existing','Locations [1/1]','Posts and captions','Done.'):
                self.assertIn(msg,err.getvalue())

    @patch('analyzer.curator.native',side_effect=fake_native)
    @patch('analyzer.curator.time.sleep')
    def test_png_and_post_scores(self,*_):
        (self.root/'12.PNG').write_bytes(b'png')
        c.analyze(self.root,self.project,True)
        doc = self.read()
        images = [i for i in doc['images'] if not i.get('excluded')]
        self.assertIn('12.PNG',[i['filename'] for i in images])
        self.assertEqual(len({i['candidate_group'] for i in images}),1)
        self.assertTrue(images[0]['nearest_match']['within_threshold'])
        images[0]['aesthetics']['score'] = 91
        cfg = dict(model='test',online=True,style='natural',hashtags=1)
        parts = [dict(images=[1,2],caption='A',hashtags=['Travel'])]
        images[2]['aesthetics']['score'] = None
        cache = c.Cache(':memory:')
        with patch('analyzer.curator.infer',return_value={'posts':parts}):
            posts = list(c.curate(images[:2],cfg,self.project,cache,[]))
        self.assertEqual(posts[0]['average_score'],50.5)
        split = parts + [dict(images=[3],caption='B',hashtags=['Travel'])]
        with patch('analyzer.curator.infer',return_value={'posts':split}):
            posts = list(c.curate(images,cfg,self.project,cache,[]))
        self.assertEqual(len(posts),1)
        self.assertEqual(len(posts[0]['image_ids']),3)
        self.assertIsNone(posts[0]['average_score'])
        self.assertTrue(posts[0]['caption_pending'])
        cache.db.close()

    @patch('analyzer.curator.time.sleep')
    @patch('analyzer.curator.native',side_effect=fake_native)
    def test_append_only(self,native,_):
        (self.root/'bad.jpg').unlink()
        c.analyze(self.root,self.project,True)
        old = self.read()
        self.assertIs(old['posts'][0]['posted'],False)
        old['posts'][0].update(caption='Keep this',caption_pending=False,posted=True)
        c.save(self.project/'project.json',old)
        (self.root/'a.HEIF').rename(self.root/'renamed.jpeg')
        (self.root/'c.heic').unlink()
        (self.root/'b.jpeg').write_bytes(b'replaced')
        (self.root/'copy.jpg').write_bytes(b'x')
        (self.root/'new.png').write_bytes(b'new')
        (self.root/'other.png').write_bytes(b'other')
        native.reset_mock()
        result = c.analyze(self.root,self.project,True)
        doc = self.read()
        self.assertEqual(doc['posts'][0]['image_ids'],old['posts'][0]['image_ids'])
        self.assertEqual(doc['posts'][0]['caption'],'Keep this')
        self.assertIs(doc['posts'][0]['posted'],True)
        self.assertIs(doc['posts'][1]['posted'],False)
        self.assertTrue(Path(doc['posts'][0]['images'][0]['path']).exists())
        self.assertEqual(doc['missing'],['c.heic'])
        self.assertEqual((result['new_images'],result['new_posts']),(2,1))
        self.assertEqual(len(doc['posts'][1]['image_ids']),2)
        self.assertEqual([len(x.kwargs['paths']) for x in native.call_args_list if x.args[0]=='distances'],[2])
        native.reset_mock()
        with patch('analyzer.curator.model') as model:
            self.assertEqual(c.analyze(self.root,self.project)['new_posts'],0)
            model.assert_not_called()
        native.assert_not_called()
        self.assertEqual(self.read()['posts'][0]['image_ids'],doc['posts'][0]['image_ids'])

    @patch('analyzer.curator.time.sleep')
    @patch('analyzer.curator.native',side_effect=fake_native)
    def test_skip_known_paths(self,native,_):
        (self.root/'bad.jpg').unlink()
        with self.assertRaisesRegex(ValueError,'--input'):
            c.analyze(None,self.project)
        c.analyze(self.root,self.project,True)
        saved = self.read()
        native.reset_mock()
        with patch('analyzer.curator.hashlib.file_digest') as digest:
            self.assertEqual(c.analyze(self.root,self.project)['new_images'],0)
            digest.assert_not_called()
        native.assert_not_called()
        self.assertEqual(self.read()['posts'],saved['posts'])

    @patch('analyzer.curator.time.sleep')
    @patch('analyzer.curator.native',side_effect=fake_native)
    def test_change_input(self,native,_):
        first = self.root/'first'
        second = self.root/'second'
        first.mkdir()
        second.mkdir()
        (first/'one.jpg').write_bytes(b'first')
        (second/'one.jpg').write_bytes(b'second')
        (second/'copy.jpg').write_bytes(b'first')
        c.analyze(first,self.project,True)
        path = self.project/'project.json'
        old = self.read()
        del old['images'][0]['source_directory']
        path.write_text(json.dumps(old))
        native.reset_mock()
        with patch('sys.stderr',new_callable=io.StringIO):
            for answer in ('no','y','','\n'):
                with patch('sys.stdin',io.StringIO(answer)), self.assertRaisesRegex(ValueError,'Cancelled'):
                    c.analyze(second,self.project,True)
                self.assertEqual(self.read(),old)
            native.assert_not_called()
            with patch('sys.stdin',io.StringIO('yes\n')):
                self.assertEqual(c.analyze(second,self.project,True)['new_images'],1)
            doc = self.read()
            self.assertEqual(doc["posts"][:1],old["posts"])
            self.assertEqual([i['source_directory'] for i in doc['images'] if not i.get('excluded')],[str(first.resolve()),str(second.resolve())])
            self.assertEqual(doc['missing'],[])
            self.assertEqual(c.analyze(second,self.project,True)['new_images'],0)
            with patch('sys.stdin',io.StringIO('yes\n')):
                self.assertEqual(c.analyze(first,self.project,True)['new_images'],0)

    @patch('analyzer.curator.native',side_effect=fake_native)
    @patch('analyzer.curator.time.sleep')
    def test_legacy_and_manual_edits(self,*_):
        (self.root/'bad.jpg').unlink()
        c.analyze(self.root,self.project,True)
        doc=self.read()
        a,b,d=[i['id'] for i in doc['images']]
        doc['suggested_posts']=doc.pop('posts')
        c.save(self.project/'analysis.json',doc)
        (self.project/'project.json').unlink()
        c.save(self.project/'draft.json',dict(schema_version='1.0',project_id=doc['project_id'],
               known=[a,b,d],excluded=[b],posts=[dict(id='manual',ids=[a],title='Trip',
               caption='Edited',hashtags='#Lakes',city='Milan',status='draft')]))
        c.analyze(self.root,self.project,True)
        saved=self.read()
        self.assertEqual(saved['unassigned'],[d])
        self.assertEqual(saved['posts'][0]['caption'],'Edited')
        self.assertNotIn('status',saved['posts'][0])
        self.assertEqual(saved['posts'][0]['location'],{'city':'Milan'})
        (self.root/'another.jpeg').write_bytes(b'new')
        c.analyze(self.root,self.project,True)
        after=self.read()
        self.assertEqual(after['posts'][0],saved['posts'][0])
        self.assertEqual(len(after['posts']),2)
        self.assertEqual(after['unassigned'],[d])

    def read(self):
        return json.loads((self.project/'project.json').read_text())

    @patch('analyzer.curator.time.sleep')
    @patch('analyzer.curator.model',return_value='test')
    @patch('analyzer.curator.native',side_effect=fake_native)
    @patch('analyzer.curator.infer')
    def test_incremental(self,infer,native,*_):
        infer.side_effect = [dict(city='Paris',confidence='high',evidence='Eiffel Tower',evidence_type='landmark'),{},
                             dict(posts=[dict(images=[2,1],caption='Afternoon',hashtags=['#Paris'],location={'city':'Paris'})])]
        c.analyze(self.root,self.project)
        doc = self.read()
        self.assertEqual(len(doc['errors']),1)
        self.assertEqual(doc['images'][0]['aesthetics']['score'],10)
        self.assertEqual(doc['images'][0]['location']['city'],'Paris')
        self.assertEqual(doc['posts'][0]['location'],{'city':'Paris'})
        self.assertIsNone(doc['images'][2]['location'])
        duplicate = doc['images'][1]
        self.assertTrue(duplicate['excluded'])
        self.assertEqual(duplicate['duplicate_of'],doc['images'][0]['id'])
        self.assertNotIn(duplicate['id'],doc['posts'][0]['image_ids'])
        self.assertEqual(doc['summary']['new_duplicates'],1)
        self.assertEqual(doc['posts'][0]['hashtags'],['Paris'])
        (self.root/'bad.jpg').unlink()
        (self.root/'a.HEIF').rename(self.root/'a2.jpg')
        (self.project/'draft.json').write_text('keep')
        native.reset_mock()
        c.analyze(self.root,self.project)
        self.assertEqual(infer.call_count,3)
        self.assertTrue(all(call.args[0] in ('distances','geo') for call in native.call_args_list))
        self.assertEqual(self.read()['posts'][0]['image_ids'],doc['posts'][0]['image_ids'])
        self.assertEqual((self.project/'draft.json').read_text(),'keep')

    @patch('analyzer.curator.native',side_effect=fake_native)
    @patch('analyzer.curator.time.sleep')
    @patch('analyzer.curator.model',return_value='test')
    @patch('analyzer.curator.infer',return_value={'posts':[]})
    def test_bad_output(self,*_):
        c.analyze(self.root,self.project)
        doc = self.read()
        self.assertEqual(doc['summary']['pending_captions'],1)
        self.assertEqual(len(doc['posts'][0]['image_ids']),2)
        doc['posts'][0]['image_ids'].pop()
        with self.assertRaises(ValueError):
            c.validate(doc)

    @patch('analyzer.curator.native',side_effect=fake_native)
    @patch('analyzer.curator.time.sleep')
    def test_limit_and_update(self,*_):
        (self.project/'project.toml').write_text('max_images=1')
        c.analyze(self.root,self.project,True)
        self.assertEqual(len(self.read()['posts']),2)
        (self.root/'c.heic').unlink()
        (self.root/'new.jpg').write_bytes(b'z')
        c.analyze(self.root,self.project,True)
        self.assertEqual(self.read()['missing'],['c.heic'])
        self.assertEqual(len(self.read()['images']),4)

    @patch('analyzer.curator.native',return_value={'country':'Italy'})
    @patch('analyzer.curator.time.sleep')
    def test_gps_first(self,*_):
        cache = c.Cache(':memory:')
        place = c.location({'gps':[1,2]},dict(geocode=True),None,cache)
        self.assertEqual(place['source'],'exif_geocoding')
        cache.db.close()

    @patch('analyzer.curator.codex_location')
    @patch('analyzer.curator.infer')
    def test_confidence_fallback(self,local,cloud):
        cache = c.Cache(':memory:')
        cfg = dict(model='local',online=True,codex_fallback=True)
        item=dict(gps=None,sha256='one',thumbnail='preview.jpg')
        local.return_value=dict(city='London',confidence='medium',evidence_type='landmark',evidence='tower')
        cloud.return_value=dict(city='Paris',confidence='high',evidence_type='landmark',evidence='Eiffel Tower')
        self.assertEqual(c.location(item,cfg,self.project,cache)['source'],'codex')
        self.assertEqual([x['accepted'] for x in item['location_checks']],[False,True])
        self.assertEqual(c.location(item,cfg,self.project,cache)['city'],'Paris')
        cloud.assert_called_once_with(self.project/'preview.jpg')
        local.return_value=cloud.return_value
        self.assertEqual(c.location(dict(item,sha256='two'),cfg,self.project,cache)['source'],'vision_llm')
        self.assertEqual(cloud.call_count,1)
        local.return_value=dict(city='London',confidence='high',evidence='generic skyline')
        cloud.return_value=dict(city='London',confidence='low',evidence_type='none')
        self.assertIsNone(c.location(dict(item,sha256='three'),cfg,self.project,cache))
        self.assertEqual(cloud.call_count,2)
        cfg['codex_fallback']=False
        self.assertIsNone(c.location(dict(item,sha256='four'),cfg,self.project,cache))
        self.assertEqual(cloud.call_count,2)
        cache.db.close()

    @patch('analyzer.curator.subprocess.run')
    def test_codex_cli(self,run):
        def simulate(args,**kw):
            self.assertIn('--ephemeral',args)
            self.assertEqual(args[args.index('--sandbox')+1],'read-only')
            self.assertEqual(Path(args[args.index('--image')+1]).read_bytes(),b'preview')
            Path(args[args.index('--output-last-message')+1]).write_text('{"confidence":"unknown"}')
        run.side_effect=simulate
        preview=self.project/'test.jpg'
        preview.write_bytes(b'preview')
        self.assertEqual(c.codex_location(preview),dict(confidence='unknown'))

    def test_landmark_without_viewpoint(self):
        item=dict(id='photo',filename='photo.heic',aesthetics={'score':92})
        value=dict(landmark='Mount Fuji',city='',region='',country='Japan',confidence='high',
                   evidence='Distinctive peak',evidence_type='landmark')
        item['location']=c.assess_location(item,value,'codex')
        doc=dict(images=[item],posts=[dict(image_ids=['photo'],caption='Still water')],summary={},source_directory='/photos')
        c.finalize(doc)
        self.assertIsNone(doc['posts'][0]['location'])
        self.assertEqual(item['location_checks'][0]['place'],dict(landmark='Mount Fuji',country='Japan'))

    def test_featured_place_across_carousel(self):
        images=[dict(id=str(n),filename=str(n),aesthetics={'score':90},location=place)
                for n,place in enumerate([{'country':'Japan'},{'landmark':'Mount Fuji','country':'Japan'}])]
        post=dict(image_ids=['0','1'],caption='Mount Fuji')
        doc=dict(images=images,posts=[post],summary={},source_directory='/photos')
        c.finalize(doc)
        self.assertIsNone(post['location'])
        post['location']={'name':'Lake Kawaguchi'}
        c.finalize(doc)
        self.assertEqual(post['location'],{'name':'Lake Kawaguchi'})
