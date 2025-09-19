import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:path_provider/path_provider.dart';


class Produto {
  final int? id; 
  final int? serverId; 
  final String nome;
  final double preco;
  final String descricao;

  Produto({
    this.id,
    this.serverId,
    required this.nome,
    required this.preco,
    required this.descricao,
  });

  Produto copyWith({
    int? id,
    int? serverId,
    String? nome,
    double? preco,
    String? descricao,
  }) {
    return Produto(
      id: id ?? this.id,
      serverId: serverId ?? this.serverId,
      nome: nome ?? this.nome,
      preco: preco ?? this.preco,
      descricao: descricao ?? this.descricao,
    );
  }

  factory Produto.fromServerJson(Map<String, dynamic> json) {
    return Produto(
      serverId: json['id'] is int ? json['id'] : int.tryParse('${json['id']}'),
      nome: '${json['nome'] ?? ''}',
      preco: (json['preco'] is num) ? (json['preco'] as num).toDouble() : double.tryParse('${json['preco']}') ?? 0.0,
      descricao: '${json['descricao'] ?? ''}',
    );
  }

  Map<String, dynamic> toLocalMap() {
    return {
      'id': id,
      'server_id': serverId,
      'nome': nome,
      'preco': preco,
      'descricao': descricao,
    };
  }

  factory Produto.fromLocalMap(Map<String, dynamic> map) {
    return Produto(
      id: map['id'] as int?,
      serverId: map['server_id'] as int?,
      nome: map['nome'] as String? ?? '',
      preco: (map['preco'] is num) ? (map['preco'] as num).toDouble() : double.tryParse('${map['preco']}') ?? 0.0,
      descricao: map['descricao'] as String? ?? '',
    );
  }
}


class RemoteService {
  static const String baseUrl = 'http://10.0.2.2:3001';

  Future<List<Produto>> fetchProdutos() async {
    final uri = Uri.parse('$baseUrl/produtos');
    final res = await http.get(uri, headers: {'Accept': 'application/json'});

    if (res.statusCode == 200) {
      final List data = jsonDecode(res.body) as List;
      return data.map((e) => Produto.fromServerJson(e as Map<String, dynamic>)).toList();
    } else {
      throw Exception('Falha ao carregar produtos do servidor (${res.statusCode})');
    }
  }
  
  Future<Produto> addProduto(Produto produto) async {
    final uri = Uri.parse('$baseUrl/produtos');
    final res = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'nome': produto.nome,
        'preco': produto.preco,
        'descricao': produto.descricao,
      }),
    );

    if (res.statusCode == 201) {
      final data = jsonDecode(res.body);
      return Produto.fromServerJson(data);
    } else {
      throw Exception('Falha ao adicionar produto no servidor (${res.statusCode})');
    }
  }
  
  Future<Produto> updateProduto(Produto produto) async {
    if (produto.serverId == null) {
      throw Exception('Não é possível atualizar um produto sem ID no servidor');
    }
    
    final uri = Uri.parse('$baseUrl/produtos/${produto.serverId}');
    final res = await http.put(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'nome': produto.nome,
        'preco': produto.preco,
        'descricao': produto.descricao,
      }),
    );

    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return Produto.fromServerJson(data);
    } else {
      throw Exception('Falha ao atualizar produto no servidor (${res.statusCode})');
    }
  }
  
  Future<bool> deleteProduto(int serverId) async {
    final uri = Uri.parse('$baseUrl/produtos/$serverId');
    final res = await http.delete(uri);

    return res.statusCode == 200;
  }
}

class LocalDb {
  static final LocalDb _instance = LocalDb._internal();
  factory LocalDb() => _instance;
  LocalDb._internal();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    final path = p.join(dir.path, 'catalogo_local.db');
    _db = await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE produtos (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            server_id INTEGER,
            nome TEXT NOT NULL,
            preco REAL NOT NULL,
            descricao TEXT
          )
        ''');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_produtos_server_id ON produtos(server_id)');
      },
    );
    return _db!;
  }

  Future<List<Produto>> getAll() async {
    final db = await database;
    final result = await db.query('produtos', orderBy: 'id DESC');
    return result.map((e) => Produto.fromLocalMap(e)).toList();
  }

  Future<int> insert(Produto p) async {
    final db = await database;
    return db.insert('produtos', p.toLocalMap()..remove('id'));
  }

  Future<int> update(Produto p) async {
    if (p.id == null) return 0;
    final db = await database;
    return db.update('produtos', p.toLocalMap()..remove('id'), where: 'id = ?', whereArgs: [p.id]);
  }

  Future<int> delete(int id) async {
    final db = await database;
    return db.delete('produtos', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> upsertByServerId(List<Produto> serverProdutos) async {
    final db = await database;
    final batch = db.batch();

    for (final sp in serverProdutos) {
      if (sp.serverId == null) {
        batch.insert('produtos', sp.toLocalMap()..remove('id'));
        continue;
      }
      batch.update(
        'produtos',
        sp.toLocalMap()..remove('id'),
        where: 'server_id = ?',
        whereArgs: [sp.serverId],
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      batch.insert(
        'produtos',
        sp.toLocalMap()..remove('id'),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }

    await batch.commit(noResult: true);
  }

  Future<void> syncBidirecional() async {
    final localProdutos = await getAll();
    
    try {
      final remoteService = RemoteService();
      final remoteProdutos = await remoteService.fetchProdutos();
      
      for (final localProduto in localProdutos) {
        if (localProduto.serverId != null) {
          bool existsOnServer = remoteProdutos.any((p) => p.serverId == localProduto.serverId);
          
          if (existsOnServer) {
            try {
              await remoteService.updateProduto(localProduto);
            } catch (e) {
              print('Erro ao atualizar produto no servidor: $e');
            }
          } else {
            try {
              final novoProdutoRemoto = await remoteService.addProduto(localProduto);
              await update(localProduto.copyWith(serverId: novoProdutoRemoto.serverId));
            } catch (e) {
              print('Erro ao adicionar produto no servidor: $e');
            }
          }
        } else {
          try {
            final novoProdutoRemoto = await remoteService.addProduto(localProduto);
            await update(localProduto.copyWith(serverId: novoProdutoRemoto.serverId));
          } catch (e) {
            print('Erro ao adicionar produto no servidor: $e');
          }
        }
      }
      
      for (final remotoProduto in remoteProdutos) {
        bool existsLocally = localProdutos.any((p) => p.serverId == remotoProduto.serverId);
        
        if (!existsLocally) {
          await insert(remotoProduto);
        }
      }
    } catch (e) {
      print('Erro na sincronização bidirecional: $e');
      rethrow;
    }
  }

  Future<void> updateFromServer(List<Produto> serverProdutos) async {
    await upsertByServerId(serverProdutos);
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CatalogApp());
}

class CatalogApp extends StatelessWidget {
  const CatalogApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Catálogo de Produtos (Offline)',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      ),
      home: const ProdutosScreen(),
    );
  }
}

class ProdutosScreen extends StatefulWidget {
  const ProdutosScreen({super.key});

  @override
  State<ProdutosScreen> createState() => _ProdutosScreenState();
}

class _ProdutosScreenState extends State<ProdutosScreen> {
  final _local = LocalDb();

  List<Produto> _produtos = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initLoad();
  }

  Future<void> _initLoad() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final locais = await _local.getAll();
      setState(() => _produtos = locais);

      await _local.syncBidirecional();

      final atualizados = await _local.getAll();
      setState(() => _produtos = atualizados);
    } catch (e) {
      setState(() => _error = 'Falha ao sincronizar: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _sync() async {
    try {
      await _local.syncBidirecional();
      
      final atualizados = await _local.getAll();
      setState(() => _produtos = atualizados);
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sincronizado com o servidor!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao sincronizar: $e')),
        );
      }
    }
  }

  Future<void> _addOrEdit({Produto? editing}) async {
    final nomeCtrl = TextEditingController(text: editing?.nome ?? '');
    final precoCtrl = TextEditingController(
      text: editing != null ? editing.preco.toStringAsFixed(2) : '',
    );
    final descCtrl = TextEditingController(text: editing?.descricao ?? '');

    final isEdit = editing != null;

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isEdit ? 'Editar Produto' : 'Novo Produto'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nomeCtrl,
                decoration: const InputDecoration(labelText: 'Nome'),
                textInputAction: TextInputAction.next,
              ),
              TextField(
                controller: precoCtrl,
                decoration: const InputDecoration(labelText: 'Preço'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.next,
              ),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(labelText: 'Descrição'),
                maxLines: 3,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Salvar')),
        ],
      ),
    );

    if (result != true) return;

    final nome = nomeCtrl.text.trim();
    final preco = double.tryParse(precoCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final desc = descCtrl.text.trim();

    if (nome.isEmpty) return;

    if (isEdit) {
      final updated = editing.copyWith(nome: nome, preco: preco, descricao: desc);
      await _local.update(updated);
    } else {
      await _local.insert(Produto(nome: nome, preco: preco, descricao: desc));
    }

    final recarregados = await _local.getAll();
    setState(() => _produtos = recarregados);
    
    try {
      await _sync();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Produto salvo localmente, mas houve erro na sincronização: $e')),
        );
      }
    }
  }

  Future<void> _delete(Produto p) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Excluir Produto'),
        content: Text('Deseja excluir "${p.nome}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Excluir')),
        ],
      ),
    );
    if (confirm != true) return;

    if (p.id != null) {
      await _local.delete(p.id!);
      
      if (p.serverId != null) {
        try {
          final remote = RemoteService();
          await remote.deleteProduto(p.serverId!);
        } catch (e) {
          print('Erro ao excluir no servidor: $e');
        }
      }
      
      final recarregados = await _local.getAll();
      setState(() => _produtos = recarregados);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Catálogo (Offline)'),
        backgroundColor: primary,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Sincronizar com servidor',
            onPressed: _sync,
            icon: const Icon(Icons.sync),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, style: const TextStyle(color: Colors.red), textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _initLoad, child: const Text('Tentar novamente')),
                      ],
                    ),
                  ),
                )
              : _produtos.isEmpty
                  ? const Center(child: Text('Nenhum produto local.\nToque em + para adicionar ou sincronize.'))
                  : RefreshIndicator(
                      onRefresh: _initLoad,
                      child: ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: _produtos.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final p = _produtos[i];
                          return ListTile(
                            title: Text(p.nome),
                            subtitle: Text('R\$ ${p.preco.toStringAsFixed(2)}\n${p.descricao}'),
                            isThreeLine: p.descricao.isNotEmpty,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Editar',
                                  icon: const Icon(Icons.edit),
                                  onPressed: () => _addOrEdit(editing: p),
                                ),
                                IconButton(
                                  tooltip: 'Excluir',
                                  icon: const Icon(Icons.delete),
                                  onPressed: () => _delete(p),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
      floatingActionButton: FloatingActionButton(
        onPressed: _addOrEdit,
        child: const Icon(Icons.add),
      ),
    );
  }
}
