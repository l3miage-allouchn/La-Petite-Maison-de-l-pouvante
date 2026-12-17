package fr.petitemaison.catalog.product;

public class ProductNotFoundException extends RuntimeException {

    private static final long serialVersionUID = 1L;

    private final String productId;

    public ProductNotFoundException(String productId) {
        super("Product not found: " + productId);
        this.productId = productId;
    }

    public String getProductId() {
        return productId;
    }
}
