require_relative 'test_helper'
require 'src/api/project_product_normalizer'

class TestProjectProductNormalizer < Minitest::Test
  def normalize(items, base_url: 'https://api.example.com')
    SuTakeoff::Api::ProjectProductNormalizer.normalize(items, base_url: base_url)
  end

  def product
    {
      'id' => 'project-product-1', 'product_id' => 'product-1',
      'catalog_code' => ' P-001 ', 'project_product_code' => ' ST-03 ',
      'product_name' => '洗面龙头', 'category_name' => '卫浴五金龙头',
      'brand_name' => '摩恩', 'tag_names' => ['精装交付']
    }
  end

  def test_optional_display_fields_preserve_project_product_selection_identity
    row = normalize([product.merge(
      'spec' => ' 180 × 120 mm ', 'unit' => ' 套 ',
      'primary_image_url' => 'https://images.example.com/faucet.png?signature=a%2Fb'
    )]).first

    assert_equal 'project-product-1', row['project_product_id']
    assert_equal 'product-1', row['product_id']
    assert_equal 'ST-03', row['project_product_code']
    assert_equal 'ST-03', row['code']
    assert_equal 'P-001', row['catalog_code']
    assert_equal '洗面龙头', row['name']
    assert_equal({ 'name' => '摩恩' }, row['brand'])
    assert_equal ['精装交付'], row['tag_names']
    assert_equal '180 × 120 mm', row['spec']
    assert_equal '套', row['unit']
    assert_equal 'https://images.example.com/faucet.png?signature=a%2Fb', row['primary_image_url']
  end

  def test_current_api_without_optional_fields_remains_usable
    row = normalize({ 'items' => [nil, product, 'invalid'] }).first
    assert_equal 'project-product-1', row['project_product_id']
    assert_nil row['primary_image_url']
    assert_nil row['spec']
    assert_nil row['unit']
    assert_equal 1, normalize({ 'items' => [nil, product, 'invalid'] }).size
  end

  def test_missing_project_code_keeps_existing_catalog_fallback
    row = normalize([product.merge('project_product_code' => ' ')]).first
    assert_nil row['project_product_code']
    assert_equal 'P-001', row['code']
  end

  def test_relative_image_url_uses_api_origin_instead_of_html_dialog_file_origin
    row = normalize([product.merge('primary_image_url' => '/media/faucet.png')]).first
    assert_equal 'https://api.example.com/media/faucet.png', row['primary_image_url']

    row = normalize([product.merge('image_url' => 'media/faucet.png')],
                    base_url: 'http://127.0.0.1:8001/').first
    assert_equal 'http://127.0.0.1:8001/media/faucet.png', row['primary_image_url']

    row = normalize([product.merge('primary_image_url' => '//cdn.example.com/faucet.png')]).first
    assert_equal 'https://cdn.example.com/faucet.png', row['primary_image_url']
  end

  def test_unsafe_or_invalid_image_urls_are_not_forwarded
    [
      'file:///etc/passwd', 'javascript:alert(1)', 'data:image/png;base64,abc',
      'ftp://example.com/image.png', 'https://user:password@example.com/a.png',
      'https://', 'https://example.com/bad path.png', 123, { 'url' => '/image.png' }
    ].each do |url|
      row = normalize([product.merge('primary_image_url' => url)]).first
      assert_nil row['primary_image_url'], "must reject #{url.inspect}"
    end
  end

  def test_category_hierarchy_fields_are_preserved
    row = normalize([product.merge(
      'category_id' => ' cat-201 ',
      'category_parent_id' => ' cat-100 ',
      'category_parent_name' => ' 卫浴洁具 ',
      'category_name' => ' 配件 '
    )]).first

    assert_equal 'cat-201', row['category_id']
    assert_equal 'cat-100', row['category_parent_id']
    assert_equal '卫浴洁具', row['category_parent_name']
    assert_equal '配件', row['category_name']
  end

  def test_blank_or_non_text_optional_fields_are_omitted
    row = normalize([product.merge(
      'spec' => {}, 'unit' => ' ', 'primary_image_url' => '',
      'category_id' => '', 'category_parent_id' => nil, 'category_parent_name' => '  '
    )]).first
    assert_nil row['spec']
    assert_nil row['unit']
    assert_nil row['primary_image_url']
    assert_nil row['category_id']
    assert_nil row['category_parent_id']
    assert_nil row['category_parent_name']
  end

  def test_tag_names_are_always_an_array_of_text
    assert_equal [], normalize([product.merge('tag_names' => '精装交付')]).first['tag_names']
    assert_equal [], normalize([product.merge('tag_names' => nil)]).first['tag_names']
    assert_equal ['精装交付', '样板间'],
                 normalize([product.merge('tag_names' => [' 精装交付 ', 1, nil, '', '样板间'])]).first['tag_names']
  end

  def test_filter_options_keep_two_level_groups_and_tags
    result = SuTakeoff::Api::ProjectProductNormalizer.normalize_filter_options(
      'category_groups' => [
        { 'name' => '卫浴', 'children' => ['龙头', ' 花洒 ', '龙头', nil] },
        { 'name' => '灯具', 'children' => [] },
        { 'name' => ' ', 'children' => ['无名'] },
        'invalid'
      ],
      'tags' => ['精装交付', ' 样板间 ', 1, '精装交付']
    )

    assert_equal [{ 'name' => '卫浴', 'children' => %w[龙头 花洒] },
                  { 'name' => '灯具', 'children' => ['灯具'] }], result['category_groups']
    assert_equal %w[精装交付 样板间], result['tags']
  end

  def test_filter_options_tolerate_invalid_response
    assert_equal({ 'category_groups' => [], 'tags' => [] },
                 SuTakeoff::Api::ProjectProductNormalizer.normalize_filter_options(nil))
  end
end
